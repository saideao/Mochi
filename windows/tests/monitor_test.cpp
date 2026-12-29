#include "monitor.h"
#include "paths.h"
#include <algorithm>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string_view>

namespace {
using namespace mochi;
namespace fs = std::filesystem;

struct Fixture {
    fs::path home = fs::temp_directory_path() /
        (L"mochi-monitor-" + std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(nowMs()));
    Paths paths{home, home / L"codex", home / L"claude", home / L"gemini", home / L"data"};
    HWND window = nullptr;

    Fixture() {
        if (!fs::create_directory(home)) throw std::runtime_error("fixture directory already exists");
    }
    ~Fixture() {
        if (window) DestroyWindow(window);
        std::error_code ec;
        fs::remove_all(home, ec);
    }

    void prepare() {
        // No visible application or user profile. Make both watched roots
        // available before Monitor constructs the directory observer.
        fs::create_directories(paths.data / L"events");
        fs::create_directories(paths.codex / L"sessions/2019/01/02");
        window = CreateWindowExW(0, L"STATIC", L"", 0, 0, 0, 0, 0,
                                 HWND_MESSAGE, nullptr, GetModuleHandleW(nullptr), nullptr);
        if (!window) throw std::runtime_error("create message-only window");
    }
};

void write(const fs::path& path, std::string_view text, bool append = false) {
    std::ofstream file(path, std::ios::binary | (append ? std::ios::app : std::ios::trunc));
    file << text;
    file.close();
    if (!file) throw std::runtime_error("write fixture");
}

template<class Predicate>
void waitFor(HWND window, Monitor& monitor, const char* phase, Predicate matches) {
    const ULONGLONG deadline = GetTickCount64() + 7000;
    for (;;) {
        MSG msg{};
        while (PeekMessageW(&msg, window, WM_SNAPSHOT, WM_SNAPSHOT, PM_REMOVE)) {
            auto snapshot = monitor.take();
            if (snapshot.error) throw std::runtime_error("monitor reported an error");
            std::erase_if(snapshot.rows, [](const Row& row) { return row.openOnly; });
            if (matches(snapshot.rows)) return;
        }
        auto now = GetTickCount64();
        if (now >= deadline) throw std::runtime_error(phase);
        if (MsgWaitForMultipleObjectsEx(0, nullptr, static_cast<DWORD>(deadline - now),
                                        QS_POSTMESSAGE, MWMO_INPUTAVAILABLE) == WAIT_FAILED)
            throw std::runtime_error("waiting for WM_SNAPSHOT");
    }
}

void run() {
    Fixture f;
    f.prepare();
    const auto dir = f.paths.codex / L"sessions/2019/01/02";
    const auto log = dir / L"fixture.jsonl";
    const auto hook = f.paths.data / L"events/codex-fixture.json";
    write(log, R"({"type":"session_meta","payload":{"id":"fixture","originator":"codex_cli_rs","cwd":"D:\\测试项目"}}
{"timestamp":"2019-01-02T00:00:00Z","payload":{"type":"task_started"}}
)");
    Monitor monitor(f.window, f.paths, false);
    auto expect = [&](Status status, bool prompt, const char* phase) {
        waitFor(f.window, monitor, phase, [&](const std::vector<Row>& rows) {
            if (rows.size() != 1) return false;
            const auto& s = rows.front().session;
            return s.agent == Agent::Codex && s.id == L"fixture" && s.cwd == L"D:\\测试项目" &&
                   s.origin == Origin::Terminal && s.status == status && s.prompt == prompt;
        });
    };
    expect(Status::Working, false, "initial Codex scan");

    // Never call request(). A fresh hook file is absent from the polling
    // index, so its arrival requires a directory notification.
    write(hook, R"({"kind":"permission","at":)" + std::to_string(nowMs() - 1000) + "}");
    expect(Status::Approval, true, "merge permission hook with existing transcript");
    write(log, R"({"payload":{"type":"function_call_output","call_id":"shell"}}
{"payload":{"type":"function_call","call_id":"ask","name":"request_user_input"}}
)", true);
    expect(Status::Question, false, "later tool progress clears stale permission");
    write(log, "{\"payload\":{\"type\":\"task_complete\"}}\n", true);
    expect(Status::Done, false, "completion reaches the message queue");

    const auto second = dir / L"second.jsonl";
    write(second, R"({"type":"session_meta","payload":{"id":"second","source":"cli"}}
{"payload":{"type":"task_started"}}
)");
    waitFor(f.window, monitor, "discover new session without manual refresh", [](const auto& rows) {
        return rows.size() == 2 && std::any_of(rows.begin(), rows.end(), [](const Row& row) {
            return row.session.id == L"second" && row.session.status == Status::Working;
        });
    });
    fs::remove(second);
    fs::remove(log);
    waitFor(f.window, monitor, "removed logs cannot revive superseded hook",
            [](const auto& rows) { return rows.empty(); });
    // Monitor joins its worker before Fixture destroys the message sink and files.
}
// Opt-in only. Never log paths, titles, transcript contents or session IDs.
void inspect(){
    const auto paths=profilePaths();
    if(paths.home.empty())throw std::runtime_error("No user profile");
    auto window=CreateWindowExW(0,L"STATIC",L"",0,0,0,0,0,HWND_MESSAGE,nullptr,GetModuleHandleW(nullptr),nullptr);
    if(!window)throw std::runtime_error("Cannot create message sink");
    {
        Monitor monitor(window,paths,false);
        Snapshot s;
        int count=0;
        std::array<int,6> previous{};
        const auto start=GetTickCount64();
        while(GetTickCount64()-start<15000){
            MSG message{};
            if(PeekMessageW(&message,window,WM_SNAPSHOT,WM_SNAPSHOT,PM_REMOVE)){
                s=monitor.take();
                if(s.error)throw std::runtime_error("Worker error");
                if(!count++)std::cout<<"First snapshot ms="<<GetTickCount64()-start<<"\n";
                std::array<int,6> current{};
                for(const auto& row:s.rows)if(!row.openOnly)++current[static_cast<int>(row.session.status)];
                if(current!=previous){
                    std::cout<<GetTickCount64()-start<<"ms";
                    for(int i=1;i<=5;++i)std::cout<<" "<<current[i];
                    std::cout<<" (working done maybe question approval)\n";
                    previous=current;
                }
            }else Sleep(25);
        }
        if(!count)throw std::runtime_error("No snapshots");
        std::cout<<"Snapshots="<<count<<" windows="<<s.windows.size()<<"\n";
        for(int i=0;i<3;++i){
            int icons=0,hosts=0,open=0;
            std::array<int,6> statuses{};
            for(auto& r:s.rows)if(r.session.agent==Agent(i)){
                if(r.openOnly)++open;
                else ++statuses[static_cast<int>(r.session.status)];
                if(r.icon)++icons;
                if(!r.choices.empty())++hosts;
            }
            std::cout<<std::array{"Codex","Claude","Antigravity"}[i]
                <<" icons="<<icons<<" matched="<<hosts<<" openOnly="<<open
                <<" working="<<statuses[1]<<" done="<<statuses[2]<<" maybe="<<statuses[3]
                <<" question="<<statuses[4]<<" approval="<<statuses[5]<<"\n";
        }
    }
    DestroyWindow(window);
}
} // namespace

int main(int argc,char** argv) try {
    if(argc==2 && std::string_view(argv[1])=="--inspect"){
        inspect();
        return 0;
    }
    if(argc!=1)return 2;
    run();
    std::cout << "Monitor integration test passed\n";
    return 0;
} catch (const std::exception& e) {
    std::cerr << "Monitor integration test failed: " << e.what() << '\n';
    return 1;
}
