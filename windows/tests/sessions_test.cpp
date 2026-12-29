#include "sessions.h"
#include <algorithm>
#include <ctime>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string_view>

namespace {
using namespace mochi;
namespace fs = std::filesystem;

void check(bool ok, const char* what) {
    if (!ok) throw std::runtime_error(what);
}

struct Fixture {
    fs::path home = fs::temp_directory_path() /
        (L"mochi-sessions-测试 " + std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(nowMs()));
    Paths paths{home, home / L"alternate codex", home / L"claude", home / L"gemini", home / L"data"};
    SessionReader reader{paths};
    int64_t now = nowMs();
    Fixture() { check(fs::create_directory(home), "create isolated fixture directory"); }
    ~Fixture() {
        std::error_code ec;
        fs::remove_all(home, ec);
    }

    std::vector<Session> read(std::vector<fs::path> changes = {}, int64_t later = 0, bool full = false) {
        auto result = reader.scan(full, changes, now + later);
        while (reader.hasBacklog()) result = reader.scan(false, {}, now + later);
        return result;
    }
};

void write(const fs::path& path, std::string_view text, bool append = false) {
    fs::create_directories(path.parent_path());
    std::ofstream file(path, std::ios::binary | (append ? std::ios::app : std::ios::trunc));
    file << text;
    file.close();
    check(file.good(), "fixture write");
}

std::string iso(int64_t ms) {
    auto time = static_cast<time_t>(ms / 1000);
    std::tm t{};
    gmtime_s(&t, &time);
    char buffer[32]{};
    std::strftime(buffer, sizeof(buffer), "%FT%TZ", &t);
    return buffer;
}

Session get(const std::vector<Session>& rows, std::wstring_view id) {
    for (const auto& s : rows) if (s.id == id) return s;
    throw std::runtime_error("missing fixture session");
}

// The desktop client can mark both rows DONE with identical timestamps.
// A caller can also pipe a test session's two records through this same check.
void antigravityPair(std::string input,std::string response){
    Fixture f;
    const auto log=f.paths.gemini/L"antigravity/brain/pair/.system_generated/logs/transcript.jsonl";
    write(log,input+"\n");
    const auto pending=get(f.read({log}),L"pair");
    check(pending.agent==Agent::Antigravity && pending.origin==Origin::Desktop &&
          pending.status==Status::Working,"USER_INPUT with DONE is a new request");
    write(log,response+"\n",true);
    auto done=get(f.read({log}),L"pair");
    check(done.status==Status::Done && done.since==pending.since,
          "PLANNER_RESPONSE without tools closes a same-time request");
}

void codex() {
    Fixture f;
    const auto day = f.paths.codex / L"sessions/2019/02/03";
    const auto log = day / L"rollout-2019-02-03-00000000-0000-0000-0000-000000000001.jsonl";
    const auto event = f.paths.data / L"events/codex-thread.json";
    const std::string hook = R"({"kind":"permission","pid":123,"host":"ChatGPT.exe","at":)" +
        std::to_string(f.now - 10'000) + "}";
    write(event, hook);
    auto s = get(f.read({event}), L"thread");
    check(s.status == Status::Approval && s.prompt && s.pid == 123, "permission before first log");
    const std::string meta = R"({"type":"session_meta","payload":{"id":"thread","originator":"Codex Desktop","source":"vscode","cwd":"D:\\项目甲","instructions":")" +
        std::string(300000, 'x') + "\"}}\r\n";
    const std::string started = "{\"timestamp\":\"" + iso(f.now - 20'000) + "\",\"payload\":{\"type\":\"task_started\"}}\n";
    write(log, meta + started);
    auto rows = f.read({}, 0, true);
    check(rows.size() == 1 && rows[0].status == Status::Approval && rows[0].pid == 123 &&
          rows[0].cwd == L"D:\\项目甲" && rows[0].origin == Origin::Desktop,
          "resumed historical desktop session merges with hook and keeps original Unicode path");
    const std::string answer = R"({"payload":{"type":"function_call_output","call_id":"old","output":")" +
        std::string(540000, 'x') + "\"}}\n";
    write(log, answer, true);
    check(get(f.read({log}), L"thread").status == Status::Working, "later progress clears request");
    SessionReader cold(f.paths);
    check(get(cold.scan(true, {}, f.now), L"thread").status == Status::Working, "large tail read on cold start");
    write(log, R"({"payload":{"type":"function_call","call_id":"q","name":"request_user_input"}}
{"payload":{"type":"custom_tool_call","call_id":"shell","name":"shell"}}
)", true);
    check(get(f.read(), L"thread").status == Status::Question, "parallel tool leaves question visible");
    const std::string reply = R"({"payload":{"type":"function_call_output","call_id":"q"}})";
    write(log, reply.substr(0, 18), true);
    check(get(f.read({log}), L"thread").status == Status::Question, "partial reply");
    write(log, reply.substr(18) + "\n", true);
    check(get(f.read({log}), L"thread").status == Status::Working, "completed reply");
    check(get(f.read({}, 100'000), L"thread").status == Status::Maybe, "quiet tool timeout");
    check(get(f.read({}, 1'900'000), L"thread").status == Status::Idle, "abandoned turn");
    write(log, meta + "{\"payload\":{\"type\":\"turn_aborted\"}}\n");
    check(get(f.read({log}), L"thread").status == Status::Done, "truncated file resets turn");
    fs::remove(log);
    check(f.read({day}).empty(), "directory deletion does not revive stale prompt");
    write(log, R"({"type":"session_meta","payload":{"id":"thread","source":{"subagent":"review"}}}
{"payload":{"type":"task_started"}}
)");
    check(f.read({log}).empty(), "exclude child with matching reported id");
    write(log, "");
    check(f.read({log}).empty(), "empty log");
    write(log, meta + started + R"({"payload":{"type":"function_call","call_id":"a","name":"exec_command","arguments":"{\"sandbox_permissions\":\"require_escalated\",\"yield_time_ms\":1000}"}}
)", true);
    check(get(f.read({}, 7'000), L"thread").status == Status::Approval, "late first write and inferred approval");
    check(f.read({}, 13 * 3600'000).empty(), "age out after 12 hours");
}

void otherAgents() {
    Fixture f;
    auto claude = f.paths.claude / L"projects/C---/c.jsonl";
    auto anti = f.paths.gemini / L"antigravity/brain/a/.system_generated/logs/transcript.jsonl";
    write(claude, R"({"type":"user","entrypoint":"sdk-cli","cwd":"C:\\项目乙"}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"AskUserQuestion"}]}}
{"isSidechain":true,"type":"assistant","message":{"stop_reason":"end_turn"}}
)");
    write(anti, R"({"type":"USER_INPUT","status":"DONE","created_at":"2026-01-01T08:00:00.123456+08:00"}
)");
    auto rows = f.read({}, 0, true);
    auto c = get(rows, L"c"), a = get(rows, L"a");
    check(c.status == Status::Question && c.origin == Origin::Terminal && c.cwd == L"C:\\项目乙",
          "Claude SDK CLI ignores sidechains");
    check(a.status == Status::Working && a.origin == Origin::Desktop && a.since == 1'767'225'600'123,
          "Antigravity user DONE starts work and parses offset");
    write(anti, R"({"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-01-01T00:00:00.123Z"}
)", true);
    write(claude, R"({"type":"assistant","message":{"stop_reason":"end_turn"}}
{"type":"progress"}
)", true);
    rows = f.read({anti, claude});
    check(get(rows, L"a").status == Status::Done && get(rows, L"c").status == Status::Done,
          "semantic completion survives equal timestamps and trailing records");
    write(anti, R"({"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command","args":{"BypassSandbox":true}}]}
)", true);
    check(get(f.read({anti}, 16'000), L"a").status == Status::Approval, "Antigravity command timeout");
    auto event = f.paths.data / L"events/claude-c.json";
    write(event, R"({"kind":"end","at":)" + std::to_string(f.now + 4000) + "}");
    check(f.read({event}, 5000).size() == 1, "closed Claude session");
    write(event, R"({"kind":"permission","at":)" + std::to_string(f.now + 2000) + "}");
    check(f.read({event}, 5000).size() == 1, "late permission cannot reopen a session");
}

void resumedHost() {
    Fixture f;
    const auto log = f.paths.codex / L"sessions/2020/04/03/host.jsonl";
    const auto event = f.paths.data / L"events/codex-host.json";
    auto entry = [&](int secondsAgo, const std::string& type) {
        return "{\"timestamp\":\"" + iso(f.now - secondsAgo * 1000) +
               "\",\"payload\":{\"type\":\"" + type + "\"}}\n";
    };
    auto hook = [&](int secondsAgo, const std::string& kind) {
        return R"({"pid":357,"host":"WindowsTerminal.exe","origin":"terminal","cwd":"C:\\old","kind":")" +
               kind + "\",\"at\":" + std::to_string(f.now - secondsAgo * 1000) + "}";
    };
    write(log, R"({"type":"session_meta","payload":{"id":"host","originator":"Codex Desktop"}})" "\n" +
               entry(50, "task_started") + entry(30, "function_call_output"));
    write(event, hook(40, "permission"));
    auto row = get(f.read({event, log}), L"host");
    check(row.status == Status::Working && row.pid == 357 && row.origin == Origin::Terminal,
          "tool result clears approval and retains the current host");
    write(log, entry(25, "task_complete") + entry(15, "task_started"), true);
    row = get(f.read({log}), L"host");
    check(!row.pid && row.host.empty() && row.origin == Origin::Desktop && row.cwd.empty(),
          "a new turn no longer targets the old terminal");
    SessionReader cold(f.paths);
    check(!get(cold.scan(true, {}, f.now), L"host").pid, "old host also discarded after restart");
    write(event, hook(17, "working"));
    check(get(f.read({event}), L"host").pid == 357, "submit hook can precede its own log");
    write(event, hook(13, "working"));
    write(log, entry(12, "task_complete") + entry(11, "task_started"), true);
    check(!get(f.read({log, event}), L"host").pid, "prior completion separates two quick turns");

    const auto claude = f.paths.claude / L"projects/work/chat.jsonl";
    const auto caller = f.paths.data / L"events/claude-chat.json";
    write(caller, hook(35, "permission"));
    write(claude, "{\"type\":\"user\",\"timestamp\":\"" + iso(f.now - 40'000) + "\"}\n" +
                  "{\"type\":\"user\",\"timestamp\":\"" + iso(f.now - 20'000) +
                  "\",\"message\":{\"content\":[{\"type\":\"tool_result\"}]}}\n");
    check(get(f.read({caller, claude}), L"chat").pid == 357, "Claude tool_result is not a new prompt");
    write(claude, "{\"type\":\"user\",\"entrypoint\":\"claude-desktop\",\"timestamp\":\"" +
                  iso(f.now - 10'000) + "\"}\n", true);
    row = get(f.read({claude}), L"chat");
    check(!row.pid && row.origin == Origin::Desktop, "Claude user prompt resets prior host");

    const auto anti = f.paths.gemini / L"antigravity/brain/anti/.system_generated/logs/transcript.jsonl";
    const auto antiHook = f.paths.data / L"events/antigravity-anti.json";
    write(antiHook, hook(35, "working"));
    write(anti, "{\"type\":\"USER_INPUT\"}\n");
    check(get(f.read({anti, antiHook}), L"anti").pid == 357, "mtime alone does not invalidate a host");
    write(anti, "{\"type\":\"USER_INPUT\",\"created_at\":\"" + iso(f.now - 15'000) + "\"}\n", true);
    row = get(f.read({anti}), L"anti");
    check(!row.pid && row.origin == Origin::Desktop, "Antigravity user input resets prior host");
}

void discovery() {
    Fixture f;
    auto folder = f.paths.claude / L"projects/name";
    for (int i = 0; i < 40; ++i)
        write(folder / (std::to_wstring(i) + L".jsonl"), "{\"type\":\"user\"}\n");
    check(f.read().empty(), "clock-only scan does not discover files");
    auto first = f.reader.scan(true, {}, f.now);
    check(first.size() <= 8 && f.reader.hasBacklog(), "cold scan yields in batches");
    auto event = f.paths.data / L"events/codex-1.json";
    write(event, R"({"kind":"question","at":)" + std::to_string(f.now) + "}");
    auto live = f.reader.scan(false, {event}, f.now);
    check(std::any_of(live.begin(), live.end(), [](const Session& s) {
        return s.agent == Agent::Codex && s.status == Status::Question;
    }), "live callback jumps ahead of history");
    check(f.read().size() == 41, "history fully drained with cross-agent duplicate ids");
}

void rotation() {
    Fixture f;
    auto project = f.paths.claude / L"projects/test";
    auto file = project / L"Main.jsonl";
    auto writer = project / L"replace.tmp";
    fs::create_directories(project);
    HANDLE lock = CreateFileW(file.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, 0, nullptr);
    check(lock != INVALID_HANDLE_VALUE, "create exclusively held file");
    auto initial = f.read({file});
    CloseHandle(lock);
    check(initial.empty(), "no state invented while writer holds file");
    const std::string user = R"({"type":"user","entrypoint":"claude-desktop","cwd":"C:\\工作目录"})";
    const auto boundary = user.find("工作") + 1;
    write(file, user.substr(0, boundary));
    check(f.read().empty(), "UTF-8 split inside a character");
    write(file, user.substr(boundary) + "\r\n", true);
    check(get(f.read(), L"Main").cwd == L"C:\\工作目录", "complete UTF-8 character on next poll");
    write(writer, R"({"type":"assistant","message":{"stop_reason":"end_turn"},"padding":")" +
          std::string(512, 'x') + "\"}\n");
    check(MoveFileExW(writer.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING) != FALSE,
          "atomic file replacement");
    auto result = get(f.read({file}), L"Main");
    check(result.status == Status::Done && result.cwd.empty(), "larger replacement resets offset and identity");
    write(project / L"subagents/other.jsonl", user);
    write(f.paths.gemini / L"antigravity/brain/x/.system_generated/logs/transcript_full.jsonl",
          "{\"type\":\"USER_INPUT\"}\n");
    check(f.read({}, 0, true).size() == 1, "ignore nested child and alternate transcript");
}
} // namespace

int main(int argc,char** argv) try {
    if(argc==2 && std::string_view(argv[1])=="--antigravity-pair"){
        std::string input,response;
        check(std::getline(std::cin,input) && std::getline(std::cin,response),"expected two records");
        antigravityPair(input,response);
        std::cout<<"Antigravity replay: Working -> Done\n";
        return 0;
    }
    if(argc!=1)return 2;
    antigravityPair(
        R"({"type":"USER_INPUT","status":"DONE","created_at":"2026-01-01T01:01:01Z"})",
        R"({"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-01-01T01:01:01Z"})");
    codex();
    otherAgents();
    resumedHost();
    discovery();
    rotation();
    std::cout << "Session tests passed\n";
    return 0;
} catch (const std::exception& e) {
    std::cerr << e.what() << '\n';
    return 1;
}
