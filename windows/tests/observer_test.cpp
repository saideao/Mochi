#include "observer.h"
#include <nlohmann/json.hpp>
#include <fstream>
#include <iostream>
#include <mutex>
#include <condition_variable>
#include <stdexcept>

using namespace mochi;
namespace fs = std::filesystem;
using Json = nlohmann::json;
namespace {
void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}
std::string read(const fs::path& path) {
    std::ifstream file(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(file), {}};
}
std::string send(const Paths& paths, Agent agent, const std::string& input) {
    HANDLE r = nullptr, w = nullptr, result = nullptr, output = nullptr;
    require(CreatePipe(&r, &w, nullptr, 4096) && CreatePipe(&result, &output, nullptr, 4096), "pipes");
    DWORD count = 0;
    auto oldIn = GetStdHandle(STD_INPUT_HANDLE);
    auto oldOut = GetStdHandle(STD_OUTPUT_HANDLE);
    WriteFile(w, input.data(), static_cast<DWORD>(input.size()), &count, nullptr);
    CloseHandle(w);
    SetStdHandle(STD_INPUT_HANDLE, r);
    SetStdHandle(STD_OUTPUT_HANDLE, output);
    const auto rc = runHook(agent, paths);
    SetStdHandle(STD_INPUT_HANDLE, oldIn);
    SetStdHandle(STD_OUTPUT_HANDLE, oldOut);
    CloseHandle(output);
    CloseHandle(r);
    char response[256];
    ReadFile(result, response, sizeof(response), &count, nullptr);
    CloseHandle(result);
    require(rc == 0, "must never block the caller");
    return std::string(response, count);
}
void verify(const Paths& p) {
    auto events = p.data / "events";
    auto config = p.codex / "hooks.json";
    const auto event = events / "codex-job.json";
    const std::string input = R"({"session_id":"job","hook_event_name":"PermissionRequest","prompt":"NEVER_STORE","cwd":"C:\\项目 A"})";
    std::wstring why;
    require(send(p,Agent::Codex,input)=="{}" && !fs::exists(events), "disabled callback");
    fs::create_directories(p.codex);
    std::string other = R"({"custom":17,"hooks":{"Stop":[{"hooks":[{"type":"command","command":"other"}]}]}})";
    std::ofstream(config) << other;
    require(configureHook(Agent::Codex, p, true, why), "enable");
    require(hookEnabled(Agent::Codex,p), "detect new hook");
    require(read(p.codex / "hooks.json.mochi-backup") == other, "first backup");
    require(configureHook(Agent::Codex, p, true, why), "second enable");
    require(Json::parse(read(config))["hooks"]["Stop"].size() == 2, "idempotent");
    std::mutex mx;
    std::condition_variable wake;
    bool armed = false, changed = false, missing = false;
    auto later = p.claude / "projects";
    {
        Observer observer(p, [&](bool full, std::vector<fs::path> hints) {
            std::lock_guard guard(mx);
            if (full) { if (armed && fs::exists(later)) missing = true; armed = true; }
            for (auto& hint : hints) if (hint == event) changed = true;
            wake.notify_all();
        });
        {
            std::unique_lock guard(mx);
            require(wake.wait_for(guard,std::chrono::seconds(2),[&]{return armed;}), "initial watch");
        }
        fs::create_directories(later);
        require(send(p,Agent::Codex,input)=="{}", "passive response");
        {
            std::unique_lock guard(mx);
            require(wake.wait_for(guard,std::chrono::seconds(2),[&]{return changed;}), "file event");
            require(wake.wait_for(guard,std::chrono::seconds(5),[&]{return missing;}), "late root");
        }
    }
    auto state = Json::parse(read(event));
    require(state["kind"]=="permission" && state["cwd"]=="C:\\项目 A" && !state.contains("prompt"),
            "state metadata only");
    send(p,Agent::Codex,R"({"session_id":"job","hook_event_name":"Stop","source":{"subagent":"review"}})");
    require(read(event).find("permission")!=std::string::npos,"child exclusion");
    send(p,Agent::Codex,R"({"session_id":"job","hook_event_name":"Stop"})");
    require(Json::parse(read(event))["kind"]=="done", "final event");
    require(configureHook(Agent::Codex,p,false,why), "disable");
    require(Json::parse(read(config)) == Json::parse(other), "unrelated settings preserved");
    require(!hookEnabled(Agent::Codex,p) && !fs::exists(event), "clean up status");
    send(p, Agent::Codex, input);
    require(!fs::exists(event), "late callback ignored");
    std::string invalid = R"({"hooks":{},"hooks":{}})";
    std::ofstream(config) << invalid;
    require(!configureHook(Agent::Codex,p,true,why) && read(config)==invalid, "reject duplicate keys");
    require(configureHook(Agent::Claude,p,true,why), "Claude hook");
    send(p, Agent::Claude,R"({"session_id":"c","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion"})");
    require(Json::parse(read(events/"claude-c.json"))["kind"]=="question", "Claude question");
    send(p, Agent::Claude,R"({"session_id":"c","hook_event_name":"SessionEnd"})");
    require(Json::parse(read(events/"claude-c.json"))["kind"]=="end", "Claude session end");
    require(configureHook(Agent::Antigravity,p,true,why), "Antigravity hook");
    auto answer = send(p, Agent::Antigravity,R"({"conversationId":"a","hookEventName":"Stop","fullyIdle":false})");
    require(Json::parse(answer)["decision"]=="stop", "Antigravity stop response");
    require(Json::parse(read(events/"antigravity-a.json"))["kind"]=="working", "background tasks");
}
} // namespace

int main() {
    try {
        const auto root = fs::temp_directory_path() / (L"Mochi 测试 " + std::to_wstring(GetCurrentProcessId())
            + L"-" + std::to_wstring(GetTickCount64()));
        require(fs::create_directory(root), "isolated temp");
        Paths p{root, root/"codex",root/"claude",root/"gemini",root/"data"};
        verify(p);
        fs::remove_all(root);
        std::cout << "Observer and hooks passed\n";
        return 0;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
