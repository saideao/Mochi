#include "sessions.h"
#include <windows.h>
#include <nlohmann/json.hpp>

#include <algorithm>
#include <charconv>
#include <ctime>
#include <deque>
#include <iterator>
#include <map>
#include <string_view>
#include <utility>

namespace mochi {
namespace {
using Json = nlohmann::json;
namespace fs = std::filesystem;
using Path = fs::path;
using namespace std::string_view_literals;
constexpr int64_t recent = 12 * 3600'000;
constexpr int64_t abandoned = 30 * 60'000;
constexpr size_t chunk = 64 * 1024;
constexpr size_t maxRead = 8 * 1024 * 1024;

const Json& field(const Json& j, const char* name) {
    static const Json none;
    auto i = j.find(name);
    return i == j.end() ? none : *i;
}

std::string_view str(const Json& j, const char* name) {
    const auto& s = field(j, name);
    return s.is_string() ? std::string_view(s.get_ref<const std::string&>()) : ""sv;
}

int64_t number(const Json& j, int64_t fallback = 0) {
    if (j.is_number_integer()) return j.get<int64_t>();
    if (j.is_string()) {
        const auto& s = j.get_ref<const std::string&>();
        int64_t n = 0;
        const auto parsed = std::from_chars(s.data(), s.data() + s.size(), n);
        if (parsed.ec == std::errc{} && parsed.ptr == s.data() + s.size()) return n;
    }
    return fallback;
}

int64_t unixMillis(FILETIME ft) {
    ULARGE_INTEGER n{};
    n.LowPart = ft.dwLowDateTime;
    n.HighPart = ft.dwHighDateTime;
    return static_cast<int64_t>(n.QuadPart / 10'000) - 11'644'473'600'000LL;
}

// Agent timestamps use ISO 8601. Preserve milliseconds and honor offsets even
// when the file is being viewed in a different local time zone.
int64_t timeOf(std::string_view s, int64_t fallback) {
    if (s.size() < 19 || s[4] != '-' || s[7] != '-' || s[10] != 'T' ||
        s[13] != ':' || s[16] != ':') return fallback;
    auto digits = [&](size_t start, size_t count) -> WORD {
        WORD n = 0;
        for (auto c : s.substr(start, count)) {
            if (c < '0' || c > '9') return 0xffff;
            n = static_cast<WORD>(10 * n + c - '0');
        }
        return n;
    };
    SYSTEMTIME t{digits(0, 4), digits(5, 2), 0, digits(8, 2),
                 digits(11, 2), digits(14, 2), digits(17, 2), 0};
    size_t i = 19;
    if (i < s.size() && s[i] == '.') {
        size_t start = ++i;
        while (i < s.size() && s[i] >= '0' && s[i] <= '9') ++i;
        if (i == start) return fallback;
        size_t n = (std::min)(i - start, size_t{3});
        t.wMilliseconds = static_cast<WORD>(digits(start, n) * (n == 1 ? 100 : n == 2 ? 10 : 1));
    }
    int offset = 0;
    if (i + 6 == s.size() && (s[i] == '-' || s[i] == '+') && s[i + 3] == ':') {
        offset = (digits(i + 1, 2) * 60 + digits(i + 4, 2)) * (s[i] == '-' ? -1 : 1);
    } else if (i != s.size() && s.substr(i) != "Z") {
        return fallback;
    }
    FILETIME stamp{};
    return SystemTimeToFileTime(&t, &stamp) ? unixMillis(stamp) - offset * 60'000LL : fallback;
}

struct Stamp {
    uint64_t fileId = 0, size = 0;
    int64_t modified = 0;
    DWORD subsecond = 0;
    bool operator==(const Stamp&) const = default;
};

struct Input {
    HANDLE h;
    explicit Input(const Path& p) : h(CreateFileW(p.c_str(), GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
        OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr)) {}
    ~Input() { if (h != INVALID_HANDLE_VALUE) CloseHandle(h); }
    Input(const Input&) = delete;
    Input& operator=(const Input&) = delete;

    bool stamp(Stamp& out) const {
        BY_HANDLE_FILE_INFORMATION info{};
        if (!GetFileInformationByHandle(h, &info) ||
            (info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY))) return false;
        out.fileId = (uint64_t(info.nFileIndexHigh) << 32) | info.nFileIndexLow;
        out.size = (uint64_t(info.nFileSizeHigh) << 32) | info.nFileSizeLow;
        out.modified = unixMillis(info.ftLastWriteTime);
        out.subsecond = info.ftLastWriteTime.dwLowDateTime;
        return true;
    }

    bool read(uint64_t at, size_t count, std::string& out) const {
        LARGE_INTEGER pos{};
        pos.QuadPart = static_cast<LONGLONG>(at);
        DWORD got = 0;
        out.resize(count);
        return SetFilePointerEx(h, pos, nullptr, FILE_BEGIN) &&
               ReadFile(h, out.data(), static_cast<DWORD>(count), &got, nullptr) && got == count;
    }
};

std::wstring wide(std::string_view s) {
    if (s.empty() || s.find('\0') != s.npos) return {};
    const int size = static_cast<int>(s.size());
    std::wstring out(s.size(), 0);
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(), size, out.data(), size);
    out.resize(n);
    return out;
}

struct Tool {
    int64_t at;
    bool question = false;
    int64_t wait = -1;
};

struct Turn {
    Session s;
    int64_t progress = 0;
    int64_t started = 0, priorProgress = 0;
    bool child = false, pending = false;
    std::map<std::string, Tool> calls;
    std::vector<Tool> steps;

    void change(Status state, int64_t at, bool moved = true) {
        s.status = state;
        s.since = at;
        if (moved) progress = (std::max)(progress, at);
    }

    void begin(int64_t timestamp) {
        priorProgress = progress;
        started = timestamp;
    }

    // A tool result supersedes the hook's status but not its host. A later
    // turn can run in a different process. Allow a submit hook immediately
    // before its own log entry, provided the previous turn already ended.
    bool sameTurn(const Session& hook) const {
        if (!started || hook.since >= started) return true;
        return hook.status == Status::Working && hook.since > priorProgress &&
               started - hook.since <= 5000;
    }

    void codex(const Json& p, int64_t at, int64_t timestamp) {
        auto type = str(p, "type");
        if (type == "task_started" || type == "task_complete" || type == "turn_aborted") {
            if (type == "task_started") begin(timestamp);
            calls.clear();
            change(type == "task_started" ? Status::Working : Status::Done, at);
        } else if (type == "function_call_output" || type == "custom_tool_call_output") {
            calls.erase(std::string(str(p, "call_id")));
            progress = (std::max)(progress, at);
        } else if (type == "function_call" || type == "custom_tool_call") {
            auto id = str(p, "call_id");
            if (id.empty()) return;
            const auto name = str(p, "name");
            Tool tool{at, name.find("request_user_input") != name.npos};
            if (name == "exec_command") {
                auto args = Json::parse(str(p, "arguments"), nullptr, false);
                if (str(args, "sandbox_permissions") == "require_escalated")
                    tool.wait = std::clamp<int64_t>(number(field(args, "yield_time_ms"), 10'000), 0, 30'000);
            }
            calls[std::string(id)] = tool;
        }
    }

    void claude(const Json& j, int64_t at, int64_t timestamp) {
        if (field(j, "isSidechain") == true) return;
        auto from = str(j, "entrypoint");
        if (!from.empty()) s.origin = from.find("desktop") != from.npos ? Origin::Desktop : Origin::Terminal;
        if (auto cwd = str(j, "cwd"); !cwd.empty()) s.cwd = wide(cwd);
        auto type = str(j, "type");
        const auto& m = field(j, "message");
        const auto& parts = field(m, "content");
        if (type == "user" && field(j, "isMeta") != true) {
            auto interrupted = [](std::string_view text) {
                return text.find("[Request interrupted by user") != text.npos;
            };
            bool stop = interrupted(str(m, "content"));
            bool toolResult = false;
            if (parts.is_array()) for (const auto& part : parts) {
                stop |= interrupted(str(part, "text"));
                toolResult |= str(part, "type") == "tool_result";
            }
            if (!stop && !toolResult) begin(timestamp);
            pending = false;
            change(stop ? Status::Done : Status::Working, at);
        } else if (type == "assistant") {
            bool tool = false, agent = false, approval = false, question = false;
            if (parts.is_array()) for (const auto& part : parts) {
                if (str(part, "type") != "tool_use") continue;
                auto name = str(part, "name");
                tool = true;
                agent |= name == "Agent" || name == "Task";
                approval |= name == "ExitPlanMode";
                question |= name == "AskUserQuestion";
            }
            auto why = str(m, "stop_reason");
            pending = tool && !agent;
            if (approval || question) change(approval ? Status::Approval : Status::Question, at, false);
            else if (!tool && (why == "end_turn" || why == "stop_sequence" ||
                     why == "max_tokens" || field(j, "isApiErrorMessage") == true)) change(Status::Done, at);
            else change(Status::Working, at, false);
        } else if (type == "system" && str(j, "subtype") == "stop_hook_summary") {
            change(Status::Done, at);
        }
    }

    void antigravity(const Json& j, int64_t at) {
        auto type = str(j, "type");
        if (type.empty() || type == "SYSTEM_MESSAGE" || type == "EPHEMERAL_MESSAGE" || type == "CHECKPOINT") return;
        change(Status::Working, at);
        if (type == "GENERIC") {
            if (!steps.empty()) steps.erase(steps.begin());
            return;
        }
        steps.clear();
        if (type == "ERROR_MESSAGE") change(Status::Done, at);
        if (type != "PLANNER_RESPONSE" || str(j, "status") == "RUNNING") return;
        const auto& tools = field(j, "tool_calls");
        if (!tools.is_array() || tools.empty()) change(Status::Done, at);
        else for (const auto& call : tools) {
            auto name = str(call, "name");
            Tool tool{at, name == "ask_question"};
            const auto& args = field(call, "args");
            if (name == "run_command" && (field(args, "BypassSandbox") == true || str(args, "BypassSandbox") == "true"))
                tool.wait = std::clamp<int64_t>(number(field(args, "WaitMsBeforeAsync"), 10'000), 0, abandoned);
            steps.push_back(tool);
        }
    }

    void consume(const Json& j, int64_t modified) {
        // File mtime may be the end of a long turn. It is useful for
        // display but cannot prove that a hook belongs to a different turn.
        const auto timestamp = timeOf(str(j, s.agent == Agent::Antigravity ? "created_at" : "timestamp"), 0);
        const auto at = timestamp ? timestamp : modified;
        if (s.agent == Agent::Antigravity) {
            if (str(j, "type") == "USER_INPUT") begin(timestamp);
            antigravity(j, at);
        } else if (s.agent == Agent::Codex) codex(field(j, "payload"), at, timestamp);
        else claude(j, at, timestamp);
    }

    Session snapshot(int64_t modified, int64_t now) const {
        Session out = s;
        if (!out.since) out.since = modified;
        if (out.status != Status::Working) return out;
        int64_t question = 0, wait = -1;
        for (const auto& [_, tool] : calls) {
            out.since = (std::max)(out.since, tool.at);
            if (tool.question) question = (std::max)(question, tool.at);
            if (tool.wait >= 0 && (wait < 0 || tool.wait < wait)) wait = tool.wait;
        }
        for (const auto& tool : steps) {
            if (tool.question) question = tool.at;
            wait = (std::max)(wait, tool.wait);
        }
        const auto quiet = now - modified;
        if (question) { out.status = Status::Question; out.since = question; }
        else if (quiet > abandoned) out.status = Status::Idle;
        else if (wait >= 0 && quiet > wait + 4000) out.status = Status::Approval;
        else if (quiet > 90'000 && (pending || !calls.empty() || !steps.empty())) out.status = Status::Maybe;
        return out;
    }
};

struct Record {
    Stamp stamp;
    Turn turn;
    uint64_t offset = 0;
    bool hook = false, ready = false, superseded = false;
};

bool hookEvent(Record& file, const Input& input) {
    std::string data;
    if (file.stamp.size > 4 * chunk || !input.read(0, file.stamp.size, data)) return false;
    auto obj = Json::parse(data, nullptr, false);
    auto kind = str(obj, "kind"), origin = str(obj, "origin");
    auto& s = file.turn.s;
    s.since = number(field(obj, "at"));
    if (kind == "permission") s.status = Status::Approval;
    else if (kind == "question") s.status = Status::Question;
    else if (kind == "done") s.status = Status::Done;
    else if (kind == "working") s.status = Status::Working;
    else if (kind != "end") return false;
    s.prompt = s.status == Status::Question || s.status == Status::Approval;
    if (origin == "desktop") s.origin = Origin::Desktop;
    else if (origin == "terminal") s.origin = Origin::Terminal;
    else if (origin == "editor") s.origin = Origin::Editor;
    s.cwd = wide(str(obj, "cwd"));
    s.host = wide(str(obj, "host"));
    s.pid = static_cast<DWORD>(number(field(obj, "pid")));
    return s.since > 0;
}


// Separate head read because Codex keeps the origin, project and parent on
// its first line, sometimes after hundreds of KiB of instructions.
bool metadata(Record& file, const Input& input) {
    std::string data;
    size_t len = static_cast<size_t>((std::min<uint64_t>)(file.stamp.size, chunk));
    for (;;) {
        if (!input.read(0, len, data)) return false;
        const auto end = data.find('\n');
        if (end != data.npos || len == file.stamp.size || len == maxRead) {
            auto j = Json::parse(std::string_view(data).substr(0, end), nullptr, false);
            const auto& p = field(j, "payload");
            if (!p.is_object() || str(j, "type") != "session_meta") return false;
            file.turn.child = !field(field(p, "source"), "subagent").is_null();
            auto& s = file.turn.s;
            const auto id = wide(str(p, "id"));
            if (!id.empty()) s.id = id;
            s.cwd = wide(str(p, "cwd"));
            std::string from(str(p, "originator"));
            for (char& c : from) if (c >= 'A' && c <= 'Z') c = static_cast<char>(c + ('a' - 'A'));
            if (from.find("desktop") != from.npos) s.origin = Origin::Desktop;
            else if (from.find("vscode") != from.npos ||
                     (from.empty() && str(p, "source") == "vscode")) s.origin = Origin::Editor;
            else if (!from.empty() || str(p, "source") == "cli") s.origin = Origin::Terminal;
            return true;
        }
        len = static_cast<size_t>((std::min<uint64_t>)(file.stamp.size, len * 2));
    }
}

bool transcript(Record& f, const Input& input, const Record* previous) {
    const auto size = f.stamp.size;
    const bool append = previous && previous->ready && previous->stamp.fileId == f.stamp.fileId &&
                        previous->stamp.size < size && size - previous->offset <= maxRead;
    if (append) {
        f.turn = previous->turn;
        f.offset = previous->offset;
    } else if (f.turn.s.agent == Agent::Codex && !metadata(f, input)) return false;
    if (f.turn.child) return true;

    size_t length = append ? static_cast<size_t>(size - f.offset)
                           : static_cast<size_t>((std::min<uint64_t>)(size, chunk));
    std::string data;
    for (;;) {
        if (!input.read(size - length, length, data)) return false;
        if (append || length == size || length >= maxRead) break;
        auto line = data.find('\n');
        if (line != data.npos && line + 1 < length) {
            if (f.turn.s.agent != Agent::Codex ||
                data.find("\"task_started\"", line) != data.npos ||
                data.find("\"task_complete\"", line) != data.npos ||
                data.find("\"turn_aborted\"", line) != data.npos) break;
        }
        length = static_cast<size_t>((std::min<uint64_t>)(size, length * 2));
    }
    size_t start = 0;
    if (!append && length < size) {
        start = data.find('\n');
        if (start == data.npos) return false;
        ++start;
        f.turn.s.status = Status::Working;
    }
    // An incomplete UTF-8 sequence or JSON value stays on disk. Read the
    // final line again on append, never keep its text in the session index.
    bool ready = append || f.turn.s.agent == Agent::Codex;
    while (start < length) {
        const auto end = data.find('\n', start);
        const auto bytes = std::string_view(data).substr(start, end - start);
        // Skip complete Codex message bodies, tool definitions and duplicate
        // metadata. Only the task/tool event types affect the current turn.
        if (end != data.npos && f.turn.s.agent == Agent::Codex &&
            bytes.find("\"task_") == bytes.npos && bytes.find("\"turn_aborted\"") == bytes.npos &&
            bytes.find("\"function_call") == bytes.npos && bytes.find("\"custom_tool_call") == bytes.npos) {
            start = end + 1;
            continue;
        }
        auto row = Json::parse(bytes, nullptr, false);
        if (row.is_object()) {
            f.turn.consume(row, f.stamp.modified);
            ready = true;
        } else if (end == data.npos) break;
        start = end == data.npos ? length : end + 1;
    }
    f.offset = size - length + start;
    return ready;
}

struct Root {
    Path path;
    Agent agent;
    Origin origin;
    unsigned depth;
};

bool numeric(const Path& p) {
    const auto& text = p.native();
    return !text.empty() && text.find_first_not_of(L"0123456789") == text.npos;
}

// Every watched root has a narrow layout. Never recursively explore project
// contents or parse the alternative Antigravity full transcript.
bool identify(const Root& root, const Path& path, Session& s) {
    auto rel = path.lexically_relative(root.path);
    if (rel.empty() || rel.is_absolute() || std::distance(rel.begin(), rel.end()) != root.depth) return false;
    for (const auto& p : rel) if (p == L"." || p == L".." || p.empty()) return false;
    s.agent = root.agent;
    s.origin = root.origin;
    s.id = path.stem().native();
    if (s.agent == Agent::Unknown) {
        if (path.extension() != L".json") return false;
        auto dash = s.id.find(L'-');
        auto name = s.id.substr(0, dash);
        if (dash == s.id.npos) return false;
        if (name == L"codex") s.agent = Agent::Codex;
        else if (name == L"claude") s.agent = Agent::Claude;
        else if (name == L"antigravity") s.agent = Agent::Antigravity;
        else return false;
        s.id.erase(0, dash + 1);
    } else if (path.extension() != L".jsonl") return false;
    else if (s.agent == Agent::Antigravity) {
        s.id = rel.begin()->native();
        if (rel != Path(s.id) / L".system_generated/logs/transcript.jsonl") return false;
    } else if (s.agent == Agent::Codex) {
        for (const auto& part : rel.parent_path()) if (!numeric(part)) return false;
        if (s.id.starts_with(L"rollout-") && s.id.size() >= 36) s.id.erase(0, s.id.size() - 36);
    }
    return !s.id.empty() && !s.id.starts_with(L".");
}

bool inside(const Path& path, const Path& folder) {
    auto parent = folder.begin();
    auto child = path.begin();
    for (; parent != folder.end(); ++parent, ++child)
        if (child == path.end() || *parent != *child) return false;
    return true;
}

struct Work {
    const Root* root;
    Path path;
    unsigned depth;
};

} // namespace

struct SessionReader::Index {
    std::vector<Root> roots;
    std::map<Path, Record> files;
    std::deque<Work> backlog;
    Path today;
    Path lastPolled;

    explicit Index(const Paths& p) {
        auto add = [&](Path path, Agent agent, Origin origin, unsigned depth) {
            if (path.is_absolute()) roots.push_back({path.lexically_normal(), agent, origin, depth});
        };
        add(p.data / L"events", Agent::Unknown, Origin::Unknown, 1);
        add(p.codex / L"sessions", Agent::Codex, Origin::Unknown, 4);
        add(p.claude / L"projects", Agent::Claude, Origin::Unknown, 2);
        add(p.gemini / L"antigravity/brain", Agent::Antigravity, Origin::Desktop, 4);
        add(p.gemini / L"antigravity-ide/brain", Agent::Antigravity, Origin::Desktop, 4);
        add(p.gemini / L"antigravity-cli/brain", Agent::Antigravity, Origin::Terminal, 4);
    }

    void update(const Root& root, const Path& path, int64_t now) {
        Record next;
        if (!identify(root, path, next.turn.s)) return;
        next.hook = root.agent == Agent::Unknown;
        Input input(path);
        if (input.h == INVALID_HANDLE_VALUE) {
            const auto err = GetLastError();
            if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) files.erase(path);
            else if (err == ERROR_SHARING_VIOLATION && !files.contains(path)) {
                // Some writers deny read access until the first flush. Keep
                // the path in the hot set even if no more notices arrive.
                next.stamp.modified = now;
                files.emplace(path, std::move(next));
            }
            return;
        }
        if (!input.stamp(next.stamp) || next.stamp.modified <= now - recent) {
            files.erase(path);
            return;
        }
        auto it = files.find(path);
        auto old = it == files.end() ? nullptr : &it->second;
        if (old && old->stamp == next.stamp) return;
        if (next.stamp.size) {
            if (next.hook) {
                next.ready = hookEvent(next, input);
                if (old && old->ready && next.ready &&
                    (old->turn.s.since > next.turn.s.since ||
                     (old->turn.s.since == next.turn.s.since && old->turn.s.status == Status::Idle))) return;
            } else next.ready = transcript(next, input, old);
        }
        files.insert_or_assign(path, std::move(next));
    }

    void refresh(const Root& root, const Path& path, int64_t now) {
        auto rel = path.lexically_relative(root.path);
        if (rel.empty() || rel.is_absolute()) return;
        for (const auto& part : rel) if (part == L"..") return;
        const auto depth = path == root.path ? 0u : static_cast<unsigned>(std::distance(rel.begin(), rel.end()));
        if (depth == root.depth) {
            update(root, path, now);
        } else if (depth < root.depth) {
            for (const auto& [known, _] : files) if (inside(known, path))
                backlog.push_front({&root, known, root.depth});
            backlog.push_front({&root, path, depth});
        }
    }

    void start(int64_t now) {
        backlog.clear();
        today.clear();
        auto seconds = static_cast<std::time_t>(now / 1000);
        std::tm local{};
        wchar_t day[16]{};
        if (localtime_s(&local, &seconds) == 0)
            std::wcsftime(day, std::size(day), L"%Y\\%m\\%d", &local);
        for (auto it = roots.rbegin(); it != roots.rend(); ++it) {
            refresh(*it, it->path, now);
            // Read today's local Codex folder right after hooks. Directory
            // enumeration order and archived years must not delay new work.
            if (it->agent == Agent::Codex && day[0]) {
                today = it->path / day;
                backlog.push_front({&*it, today, 3});
            }
        }
    }

    void enumerate(const Work& w, int64_t now) {
        const auto& root = *w.root;
        if (root.agent == Agent::Antigravity && w.depth > 0) {
            auto rel = w.path.lexically_relative(root.path);
            auto p = root.path / *rel.begin() / L".system_generated/logs/transcript.jsonl";
            if (inside(p, w.path)) {
                WIN32_FILE_ATTRIBUTE_DATA info{};
                if (GetFileAttributesExW(p.c_str(), GetFileExInfoStandard, &info) &&
                    unixMillis(info.ftLastWriteTime) > now - recent)
                    backlog.push_front({&root, p, root.depth});
            }
            return;
        }
        WIN32_FIND_DATAW info{};
        HANDLE list = FindFirstFileExW((w.path / L"*").c_str(), FindExInfoBasic, &info,
                                      FindExSearchNameMatch, nullptr, 0);
        if (list == INVALID_HANDLE_VALUE) return;
        do {
            if (info.cFileName[0] == L'.' || info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) continue;
            const auto depth = w.depth + 1;
            const bool fresh = unixMillis(info.ftLastWriteTime) > now - recent;
            if (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
                if (depth >= root.depth || (root.agent == Agent::Codex && !numeric(info.cFileName))) continue;
                Work child{&root, w.path / info.cFileName, depth};
                if (child.path == today) continue;
                // Recent projects first. Old folders may still have resumed sessions.
                if (fresh) backlog.push_front(std::move(child));
                else backlog.push_back(std::move(child));
            } else if (depth == root.depth && fresh) {
                backlog.push_front({&root, w.path / info.cFileName, depth});
            }
        } while (FindNextFileW(list, &info));
        FindClose(list);
    }

    void drain(int64_t now) {
        // Limit historical work per dispatch. Real-time file notifications
        // always go straight to update(), ahead of this queue.
        if (backlog.empty()) return;
        int directories = 32, records = 8;
        while (!backlog.empty() && directories && records) {
            auto w = std::move(backlog.front());
            backlog.pop_front();
            if (w.depth == w.root->depth) {
                update(*w.root, w.path, now);
                --records;
            } else {
                enumerate(w, now);
                --directories;
            }
        }
        if (backlog.empty()) {
            today.clear();
            backlog.shrink_to_fit();
        }
    }

    // This is the fallback for lost write notifications. Limit disk work
    // after a burst of sessions, but rotate so no open writer is starved.
    void poll(int64_t now) {
        std::vector<Path> active;
        auto it = files.upper_bound(lastPolled);
        for (size_t n = 0; n < files.size() && active.size() < 12; ++n) {
            if (it == files.end()) it = files.begin();
            const auto& [path, f] = *it++;
            if ((f.hook && f.ready) || f.turn.child) continue;
            if (now - f.stamp.modified < 120'000 ||
                (f.turn.s.status == Status::Working && now - f.stamp.modified <= abandoned)) active.push_back(path);
        }
        if (!active.empty()) lastPolled = active.back();
        for (const auto& path : active)
            for (const auto& root : roots) if (inside(path, root.path)) { update(root, path, now); break; }
    }

    std::vector<Session> snapshot(int64_t now) {
        struct Pair { Record* log = nullptr; Record* hook = nullptr; };
        std::map<std::pair<Agent, std::wstring>, Pair> sessions;
        for (auto& [_, f] : files) {
            const auto& s = f.turn.s;
            if (!f.ready || (f.hook && (s.since <= now - recent || s.since > now + 60'000))) continue;
            auto& item = sessions[{s.agent, s.id}];
            auto& selected = f.hook ? item.hook : item.log;
            if (!selected || f.stamp.modified > selected->stamp.modified) selected = &f;
        }

        std::vector<Session> out;
        for (const auto& [_, item] : sessions) {
            auto [log, event] = item;
            if (!log) {
                const auto& hook = event->turn.s;
                if (event->superseded || hook.status == Status::Idle ||
                    (hook.status == Status::Working && now - hook.since > abandoned)) continue;
                out.push_back(hook);
                continue;
            }
            if (log->turn.child) {
                if (event) event->superseded = true;
                continue;
            }
            Session s = log->turn.snapshot(log->stamp.modified, now);
            if (event) {
                const auto& hook = event->turn.s;
                if (log->turn.progress > hook.since) event->superseded = true;
                if (log->turn.sameTurn(hook)) {
                    if (s.cwd.empty()) s.cwd = hook.cwd;
                    s.pid = hook.pid;
                    s.host = hook.host;
                    if (hook.origin != Origin::Unknown) s.origin = hook.origin;
                    if (s.agent == Agent::Claude && s.status == Status::Maybe && !hook.prompt)
                        s.status = Status::Working;
                }
                if (!event->superseded) {
                    if (hook.status == Status::Idle) continue;
                    if (hook.status != Status::Working ||
                        ((s.status == Status::Idle || s.status == Status::Done) && now - hook.since < abandoned)) {
                        s.status = hook.status;
                        s.prompt = hook.prompt;
                        s.since = hook.since;
                    }
                }
            }
            out.push_back(std::move(s));
        }
        return out;
    }
};

SessionReader::SessionReader(Paths paths) : index_(std::make_unique<Index>(paths)) {}
SessionReader::~SessionReader() = default;
bool SessionReader::hasBacklog() const { return !index_->backlog.empty(); }

std::vector<Session> SessionReader::scan(bool full, const std::vector<Path>& changed, int64_t now) {
    auto& idx = *index_;
    if (full) {
        idx.start(now);
    } else if (!changed.empty()) {
        for (const auto& raw : changed) {
            auto path = raw.lexically_normal();
            for (const auto& root : idx.roots) if (inside(path, root.path)) {
                idx.refresh(root, path, now);
                break;
            }
        }
    } else if (idx.backlog.empty()) {
        idx.poll(now);
    }
    idx.drain(now);
    std::erase_if(idx.files, [now](const auto& item) { return item.second.stamp.modified <= now - recent; });
    return idx.snapshot(now);
}
} // namespace mochi
