#include "observer.h"
#include <tlhelp32.h>
#include <nlohmann/json.hpp>
#include <algorithm>
#include <array>
#include <cstddef>
#include <fstream>
#include <map>
#include <optional>
#include <set>
#include <stdexcept>
#include <thread>

namespace mochi {
namespace {
namespace fs = std::filesystem;
using Path = fs::path;
using Json = nlohmann::ordered_json;

struct Handle {
    HANDLE h = nullptr;
    explicit Handle(HANDLE value = nullptr) : h(value) {}
    ~Handle() { reset(); }
    Handle(const Handle&) = delete;
    Handle& operator=(const Handle&) = delete;
    explicit operator bool() const { return h && h != INVALID_HANDLE_VALUE; }
    void reset(HANDLE value = nullptr) {
        if (*this) CloseHandle(h);
        h = value;
    }
};

// The kernel owns the address of the buffer and OVERLAPPED until the
// completion has been collected. Keep each watch at a stable address.
struct Watch {
    Path root;
    Handle directory, signal{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    OVERLAPPED io{};
    alignas(DWORD) std::array<BYTE, 32768> bytes{};
    bool pending = false;
    explicit Watch(Path path) : root(std::move(path)) {}
    ~Watch() { close(); }
    void close() {
        if (pending) {
            CancelIoEx(directory.h, &io);
            DWORD ignored;
            GetOverlappedResult(directory.h, &io, &ignored, TRUE);
            pending = false;
        }
        directory.reset();
    }
    bool arm() {
        io = {};
        io.hEvent = signal.h;
        ResetEvent(signal.h);
        pending = !!ReadDirectoryChangesW(directory.h, bytes.data(),
            static_cast<DWORD>(bytes.size()), TRUE, FILE_NOTIFY_CHANGE_FILE_NAME |
            FILE_NOTIFY_CHANGE_DIR_NAME | FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE,
            nullptr, &io, nullptr);
        if (!pending) close();
        return pending;
    }
    bool start() {
        if (!signal || directory) return false;
        directory.reset(CreateFileW(root.c_str(), FILE_LIST_DIRECTORY,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED, nullptr));
        return directory && arm();
    }
    bool collect(std::set<Path>& changes) {
        DWORD size = 0;
        pending = false;
        if (!GetOverlappedResult(directory.h, &io, &size, FALSE)) {
            close();
            return false;
        }
        bool valid = size > 0 && size <= bytes.size();
        constexpr size_t header = offsetof(FILE_NOTIFY_INFORMATION, FileName);
        for (size_t off = 0; valid;) {
            if (size - off < header || changes.size() >= 512) { valid = false; break; }
            auto* item = reinterpret_cast<const FILE_NOTIFY_INFORMATION*>(bytes.data() + off);
            if (item->FileNameLength > size - off - header || item->FileNameLength % 2) {
                valid = false; break;
            }
            changes.emplace(root / std::wstring(item->FileName, item->FileNameLength / 2));
            if (!item->NextEntryOffset) break;
            if (item->NextEntryOffset < header || item->NextEntryOffset > size - off ||
                item->NextEntryOffset % sizeof(DWORD)) { valid = false; break; }
            off += item->NextEntryOffset;
        }
        return arm() && valid;
    }
};
} // namespace

struct Observer::Impl {
    Handle stop{CreateEventW(nullptr, TRUE, FALSE, nullptr)};
    std::vector<std::unique_ptr<Watch>> roots;
    Callback deliver;
    std::thread worker;
    Impl(const Paths& p, Callback callback) : deliver(std::move(callback)) {
        if (!stop) throw std::runtime_error("Cannot start directory observer");
        for (auto dir : {p.codex / L"sessions", p.claude / L"projects", p.data / L"events",
                p.gemini / L"antigravity/brain", p.gemini / L"antigravity-ide/brain",
                p.gemini / L"antigravity-cli/brain"}) {
            if (dir.is_absolute()) roots.push_back(std::make_unique<Watch>(dir));
        }
        worker = std::thread([this] { run(); });
    }
    ~Impl() {
        SetEvent(stop.h);
        if (worker.joinable()) worker.join();
    }
    void run() {
        // Retry missing roots without watching an entire profile or drive.
        ULONGLONG retry = 0, flush = 0;
        std::set<Path> changed;
        bool full = true;
        for (;;) {
            const auto now = GetTickCount64();
            if (now >= retry) {
                retry = now + 3000;
                for (auto& root : roots) {
                    if (root->directory && GetFileAttributesW(root->root.c_str()) == INVALID_FILE_ATTRIBUTES) {
                        root->close();
                        full = true;
                    }
                    if (root->start()) full = true;
                }
            }
            if ((full || !changed.empty()) && now >= flush) {
                if (full) changed.clear();
                try { deliver(full, {changed.begin(), changed.end()}); }
                catch (...) { /* A later notification can still be delivered. */ }
                changed.clear();
                full = false;
                flush = 0;
            }
            std::array<HANDLE, MAXIMUM_WAIT_OBJECTS> wait{stop.h};
            std::array<Watch*, MAXIMUM_WAIT_OBJECTS> active{};
            DWORD count = 1;
            for (const auto& root : roots) if (root->pending) {
                wait[count] = root->signal.h;
                active[count++] = root.get();
            }
            const auto until = flush ? (std::min)(flush, retry) : retry;
            const DWORD idx = WaitForMultipleObjects(count, wait.data(), FALSE,
                static_cast<DWORD>(until > now ? until - now : 0));
            if (idx == WAIT_TIMEOUT) continue;
            if (idx == WAIT_OBJECT_0 || idx >= count) return;
            if (!active[idx]->collect(changed)) full = true;
            if (!flush) flush = GetTickCount64() + 25;
        }
    }
};

Observer::Observer(Paths p, Callback callback)
    : impl_(std::make_unique<Impl>(p, std::move(callback))) {}
Observer::~Observer() = default;

namespace {
constexpr DWORD maxBytes = 8u * 1024 * 1024;

std::string agentName(Agent a) {
    if (a == Agent::Codex) return "codex";
    if (a == Agent::Claude) return "claude";
    if (a == Agent::Antigravity) return "antigravity";
    throw std::runtime_error("Unknown agent");
}

Path configPath(const Paths& p, Agent a) {
    if (a == Agent::Codex) return p.codex / L"hooks.json";
    if (a == Agent::Claude) return p.claude / L"settings.json";
    return p.gemini / L"config/hooks.json";
}

std::vector<std::string> events(Agent a) {
    if (a == Agent::Antigravity) return {"PreInvocation", "Stop"};
    if (a == Agent::Claude) return {"UserPromptSubmit", "PermissionRequest", "Stop", "StopFailure", "SessionEnd"};
    return {"UserPromptSubmit", "PermissionRequest", "Stop"};
}

std::string utf8(const Path& p) {
    auto u = p.u8string();
    return {reinterpret_cast<const char*>(u.data()), u.size()};
}

Json handler(Agent a, const std::string& event) {
    std::wstring image(32768, 0);
    const DWORD n = GetModuleFileNameW(nullptr, image.data(), static_cast<DWORD>(image.size()));
    if (!n || n >= image.size()) throw std::runtime_error("Cannot locate Mochi.exe");
    image.resize(n);
    std::string exe = utf8(image);
    const auto key = agentName(a);
    Json item = {{"type","command"},{"timeout", event == "SessionEnd" ? 1 : 5}};
    if (a == Agent::Claude) {
        // Direct process invocation avoids PowerShell versus Git Bash quoting.
        item["command"] = exe;
        item["args"] = {"--hook", key};
    } else if (a == Agent::Antigravity) {
        if (exe.find_first_of("%!") != std::string::npos)
            throw std::runtime_error("Move Mochi to a path without % or ! for cmd.exe");
        item["command"] = "\"" + exe + "\" --hook " + key;
    } else {
        // The Windows Codex host uses PowerShell. Literal-quote even paths
        // containing $, spaces, apostrophes or Unicode.
        std::string quoted;
        for (char c : exe) { quoted += c; if (c == '\'') quoted += c; }
        item["command"] = "& '" + quoted + "' --hook " + key;
    }
    if (a != Agent::Antigravity && event != "SessionEnd") item["async"] = true;
    return item;
}

std::optional<std::string> readFile(const Path& path) {
    const auto attributes = GetFileAttributesW(path.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES) {
        auto err = GetLastError();
        if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) return {};
        throw std::runtime_error("Cannot read configuration");
    }
    if (attributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY))
        throw std::runtime_error("Cannot modify a linked file or directory");
    std::ifstream file(path, std::ios::binary | std::ios::ate);
    auto end = static_cast<std::streamoff>(file.tellg());
    if (!file || end < 0 || end > maxBytes) throw std::runtime_error("Cannot read file or size exceeds 8 MiB");
    std::string content(static_cast<size_t>(end), '\0');
    if (!file.seekg(0).read(content.data(), end)) throw std::runtime_error("Incomplete configuration read");
    return content;
}

// Preserve other handlers, including their order. Refuse ambiguous duplicate
// keys rather than silently losing a user's settings when serializing.
Json parseJson(const std::string& bytes) {
    std::vector<std::set<std::string>> keys;
    auto check = [&](int depth, Json::parse_event_t type, Json& value) {
        using Event = Json::parse_event_t;
        if (depth > 128) throw std::runtime_error("JSON too deeply nested");
        if (type == Event::object_start) keys.emplace_back();
        if (type == Event::object_end) keys.pop_back();
        if (type == Event::key && !keys.back().insert(value.get<std::string>()).second)
            throw std::runtime_error("Duplicate JSON key");
        return true;
    };
    auto data = Json::parse(bytes, check, false);
    if (!data.is_object()) throw std::runtime_error("Expected a valid JSON object");
    return data;
}

struct Lock {
    Handle handle;
    explicit Lock(const Paths& p) {
        if (!p.data.is_absolute()) throw std::runtime_error("Invalid data directory");
        fs::create_directories(p.data);
        const auto path = p.data / L"hooks.lock";
        for (int i=0; i<50; ++i) {
            handle.reset(CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_ALWAYS,
                                     FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
            if (handle) return;
            if (GetLastError() != ERROR_SHARING_VIOLATION) break;
            Sleep(5);
        }
        throw std::runtime_error("Another configuration change is in progress");
    }
};

void publish(const Path& path, const std::string& bytes, bool replace, bool preserveAcl = false) {
    const Path tmp(path.wstring() + L".mochi-tmp-" + std::to_wstring(GetCurrentProcessId())
                                      + L"-" + std::to_wstring(GetTickCount64()));
    Handle out(CreateFileW(tmp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!out) throw std::runtime_error("Cannot create adjacent temporary file");
    DWORD written = 0;
    bool ok = WriteFile(out.h, bytes.data(), static_cast<DWORD>(bytes.size()), &written, nullptr)
              && written == bytes.size();
    out.reset();
    if (ok) ok = preserveAcl
        ? !!ReplaceFileW(path.c_str(), tmp.c_str(), nullptr, 0, nullptr, nullptr)
        : !!MoveFileExW(tmp.c_str(), path.c_str(), replace ? MOVEFILE_REPLACE_EXISTING : 0);
    if (!ok) {
        DeleteFileW(tmp.c_str());
        throw std::runtime_error("Cannot save file atomically");
    }
}

std::string groupName(Agent a) { return a == Agent::Antigravity ? "mochiWindows" : "hooks"; }

// Match only the exact object Mochi writes. An edited command, a wrapper or
// another application's configuration in the same group remains untouched.
Json entry(Agent a, const std::string& event) {
    auto command = handler(a, event);
    if (a == Agent::Antigravity) return command;
    return Json{{"hooks", Json::array({command})}};
}

bool containsEntry(const Json& root, Agent a, const std::string& event) {
    auto group = root.find(groupName(a));
    if (group == root.end() || !group->is_object()) return false;
    auto list = group->find(event);
    if (list == group->end() || !list->is_array()) return false;
    auto ours = entry(a, event);
    return std::find(list->begin(), list->end(), ours) != list->end();
}

void edit(Json& root, Agent a, bool enabled) {
    const auto key = groupName(a);
    if (!root.contains(key)) {
        if (!enabled) return;
        root[key] = Json::object();
    } else if (a == Agent::Antigravity && enabled &&
               !containsEntry(root, a, "PreInvocation") && !containsEntry(root, a, "Stop")) {
        throw std::runtime_error("The mochiWindows group belongs to another configuration");
    }
    auto& group = root.at(key);
    if (!group.is_object()) throw std::runtime_error("Invalid hooks object");
    for (const auto& event : events(a)) {
        if (!group.contains(event)) {
            if (!enabled) continue;
            group[event] = Json::array();
        }
        auto& list = group.at(event);
        if (!list.is_array()) throw std::runtime_error("Invalid hook event array");
        const auto ours = entry(a, event);
        if (enabled) {
            if (!containsEntry(root, a, event)) list.push_back(ours);
        } else {
            auto hit = std::remove(list.begin(), list.end(), ours);
            if (hit == list.end()) continue;
            list.erase(hit, list.end());
            if (list.empty()) group.erase(event);
        }
    }
    if (group.empty()) root.erase(key);
}

bool validId(const std::string& s) {
    return !s.empty() && s.size() <= 128 && s.find_first_not_of(
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-") == std::string::npos;
}

void forget(Agent a, const Paths& p) {
    auto prefix = agentName(a) + "-";
    std::error_code ec;
    for (const auto& item : fs::directory_iterator(p.data / L"events", ec)) {
        const auto name = utf8(item.path().stem());
        if (name.starts_with(prefix) && validId(name.substr(prefix.size())) &&
            item.path().extension() == L".json") DeleteFileW(item.path().c_str());
    }
}
} // namespace

bool hookEnabled(Agent a, const Paths& p) {
    try {
        const auto bytes = readFile(configPath(p, a));
        if (!bytes) return false;
        const auto doc = parseJson(*bytes);
        for (const auto& event : events(a)) if (containsEntry(doc, a, event)) return true;
    } catch (...) {}
    return false;
}

bool configureHook(Agent a, const Paths& p, bool enabled, std::wstring& error) {
    error.clear();
    try {
        Lock lock(p);
        const auto path = configPath(p, a);
        if (!path.is_absolute()) throw std::runtime_error("Expected an absolute path");
        const auto bytes = readFile(path);
        Json before = bytes ? parseJson(*bytes) : Json::object();
        Json after = before;
        edit(after, a, enabled);
        if (enabled) fs::create_directories(p.data / L"events");
        if (before != after) {
            const auto output = after.dump(2) + "\n";
            fs::create_directories(path.parent_path());
            if (bytes) {
                const Path first(path.wstring() + L".mochi-backup");
                if (!fs::exists(first)) publish(first, *bytes, false);
                publish(Path(path.wstring() + L".mochi-latest-backup"), *bytes, true);
            }
            if (readFile(path) != bytes) throw std::runtime_error("File changed, please retry");
            publish(path, output, bytes.has_value(), bytes.has_value());
        }
        if (!enabled) forget(a, p);
        return true;
    } catch (const fs::filesystem_error&) { error = L"Cannot access the configuration directory"; }
      catch (const Json::exception&) { error = L"Invalid JSON configuration"; }
      catch (const std::exception& ex) { error = Path(ex.what()).wstring(); }
      catch (...) { error = L"Cannot update configuration"; }
    return false;
}

namespace {
void identifyHost(Json& payload) {
    Handle snap(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
    if (!snap) return;
    PROCESSENTRY32W item{sizeof(item)};
    std::map<DWORD, DWORD> parents;
    if (Process32FirstW(snap.h, &item)) {
        do { parents[item.th32ProcessID] = item.th32ParentProcessID; }
        while (Process32NextW(snap.h, &item));
    }
    DWORD pid = GetCurrentProcessId();
    FILETIME born{}, exited{}, kernel{}, user{};
    if (!GetProcessTimes(GetCurrentProcess(), &born, &exited, &kernel, &user)) return;
    for (int i = 0; i < 24 && parents.contains(pid); ++i) {
        pid = parents.at(pid);
        Handle proc(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid));
        FILETIME parent{};
        if (!proc || !GetProcessTimes(proc.h, &parent, &exited, &kernel, &user) ||
            CompareFileTime(&parent, &born) > 0) return;
        born = parent;
        wchar_t name[4096];
        DWORD count = static_cast<DWORD>(std::size(name));
        if (!QueryFullProcessImageNameW(proc.h, 0, name, &count)) return;
        Path path(name);
        auto exe = path.filename().wstring();
        auto is = [&](const wchar_t* p) {return _wcsicmp(exe.c_str(), p) == 0;};
        const char* origin = nullptr;
        if (is(L"WindowsTerminal.exe") || is(L"wezterm-gui.exe") || is(L"alacritty.exe") ||
            is(L"mintty.exe")) origin = "terminal";
        if (is(L"Code.exe") || is(L"Cursor.exe") || is(L"Windsurf.exe")) origin = "editor";
        if (is(L"ChatGPT.exe") || is(L"Antigravity.exe") ||
            (is(L"Claude.exe") && fs::exists(path.parent_path() / L"resources/app.asar")) ||
            (is(L"Codex.exe") && fs::exists(path.parent_path() / L"resources/app.asar"))) origin = "desktop";
        if (origin) {
            payload["pid"] = pid;
            payload["host"] = utf8(exe);
            payload["origin"] = origin;
            return;
        }
    }
}

std::string eventKind(const std::string& event, const Json& d) {
    if (event == "UserPromptSubmit" || event == "PreInvocation") return "working";
    if (event == "PermissionRequest") {
        auto tool = d.value("tool_name", "");
        if (tool == "AskUserQuestion" || tool == "request_user_input" || tool == "ask_user_question")
            return "question";
        return "permission";
    }
    if (event == "Stop") return d.value("fullyIdle", true) ? "done" : "working";
    if (event == "StopFailure") return "done";
    if (event == "SessionEnd") return "end";
    return {};
}

void record(Agent a, const Paths& p, const Json& d, const std::string& event, int64_t at) {
    const auto id = d.value("session_id", d.value("conversationId", ""));
    const auto agentId = d.value("agent_id", "");
    if (!validId(id) || (!agentId.empty() && agentId != "main")) return;
    if (d.contains("source") && d["source"].is_object() && d["source"].contains("subagent")
        && !d["source"]["subagent"].is_null()) return;
    if (d.contains("rootConversationId") && d["rootConversationId"].is_string() &&
        d["rootConversationId"] != "" && d["rootConversationId"] != id) return;
    const auto kind = eventKind(event, d);
    if (kind.empty()) return;
    Json out = {{"kind", kind}, {"at", at}};
    if (kind != "end") {
        std::string cwd = d.value("cwd", "");
        if (cwd.empty() && d.contains("workspacePaths") && d["workspacePaths"].is_array() &&
            !d["workspacePaths"].empty()) cwd = d["workspacePaths"].front().get<std::string>();
        if (cwd.size() < 131072 && cwd.find('\0') == std::string::npos) out["cwd"] = cwd;
        identifyHost(out);
    }
    // Old callbacks still in flight must not resurrect a disabled hook.
    if (!hookEnabled(a,p)) return;
    Lock lock(p);
    if (!hookEnabled(a,p)) return;
    auto dir = p.data / L"events";
    fs::create_directories(dir);
    auto path = dir / (agentName(a) + "-" + id + ".json");
    if (const auto bytes = readFile(path)) {
        auto prior = parseJson(*bytes);
        auto last = prior.value("at", int64_t{});
        if (last > at || (last == at && prior.value("kind", "") == "end")) return;
    }
    publish(path, out.dump(), true);
}
} // namespace

int runHook(Agent a, const Paths& p) {
    // Status reporting must never grant permissions, stop the caller, or launch UI.
    const auto started = nowMs();
    const char* answer = "{}";
    try {
        auto in = GetStdHandle(STD_INPUT_HANDLE);
        std::string bytes;
        std::array<char, 8192> buffer;
        DWORD n = 0;
        while (ReadFile(in, buffer.data(), static_cast<DWORD>(buffer.size()), &n, nullptr) && n) {
            if (bytes.size() <= maxBytes) bytes.append(buffer.data(), n);
        }
        if (bytes.size() <= maxBytes) {
            const auto doc = parseJson(bytes);
            const auto event = doc.value("hook_event_name", doc.value("hookEventName", ""));
            if (a == Agent::Antigravity && event == "Stop") answer = R"({"decision":"stop"})";
            record(a,p,doc,event,started);
        }
    } catch (...) {}
    DWORD written = 0;
    WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), answer, static_cast<DWORD>(strlen(answer)), &written, nullptr);
    return 0;
}

} // namespace mochi
