#include "targets.h"

#include <iostream>
#include <stdexcept>
#include <string_view>

using namespace mochi;

namespace {
void check(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

void matchWindows() {
    auto handle = [](uintptr_t i) { return reinterpret_cast<HWND>(i); };
    const Target codex{handle(101), 13, 1, Agent::Codex, Origin::Desktop,
        L"Codex", L"Codex", LR"(C:\Apps\Codex\ChatGPT.exe)"};
    const Target claude{handle(102), 14, 1, Agent::Claude, Origin::Desktop,
        L"Claude", L"Claude", LR"(C:\Apps\Claude\Claude.exe)"};
    const Target terminal{handle(103), 25, 1, Agent::Unknown, Origin::Terminal,
        L"App — pwsh", L"Windows Terminal", LR"(C:\Apps\WindowsTerminal.exe)"};
    auto other = terminal;
    other.hwnd = handle(104);
    other.title = L"MyApp · App-dev · App.tmp · App_1 · App中";
    const Target editor{handle(105), 27, 1, Agent::Unknown, Origin::Editor,
        L"App", L"Visual Studio Code", LR"(C:\Editor\Code.exe)"};
    const std::vector<Target> windows{codex, claude, terminal, other, editor};
    Session s;
    s.agent = Agent::Claude;
    check(candidates(s, windows).empty(), "no implied desktop session for unknown sources");
    s.origin = Origin::Desktop;
    auto hit = candidates(s, windows);
    check(hit.size() == 1 && hit.front().hwnd == claude.hwnd, "desktop resolves by agent");
    s.origin = Origin::Terminal;
    s.cwd = LR"(D:\src\aPP\)";
    hit = candidates(s, windows);
    check(hit.size() == 1 && hit.front().hwnd == terminal.hwnd, "whole folder and case folding");
    check(directMatch(s,terminal) && !directMatch(s,other), "unrelated terminal requires picker");
    s.cwd = LR"(C:\项目\甲)";
    auto chinese = terminal;
    chinese.title = L"pwsh — D:/项目/甲";
    hit = candidates(s, {other, chinese});
    check(hit.size() == 1 && hit.front().hwnd == terminal.hwnd, "Chinese folder in title");
    s.cwd = LR"(D:\src\App)";
    auto duplicate = other;
    duplicate.title = L"App";
    check(candidates(s, {terminal, duplicate}).size() == 2, "do not guess duplicate projects");
    check(candidates(s, {codex, claude}).empty(), "CLI must not jump to the desktop app");
    s.origin = Origin::Editor;
    hit = candidates(s, windows);
    check(hit.size() == 1 && hit.front().hwnd == editor.hwnd, "editor excludes terminal and desktop");
    s.origin = Origin::Terminal;
    s.pid = editor.pid;
    s.host = L"code.exe";
    hit = candidates(s, windows);
    check(hit.size() == 1 && hit.front().hwnd == editor.hwnd, "explicit integrated terminal host");
    s.pid = terminal.pid;
    check(candidates(s, windows).empty(), "conflicting host and PID");
    s.host = L"WindowsTerminal.exe";
    auto stale = terminal;
    s.since = 500;
    stale.created = (11644473600000ULL + 501) * 10000;
    check(candidates(s, {stale}).empty(), "reused PID");
    s.pid = 300;
    check(candidates(s, windows).empty(), "missing host does not choose another terminal");
    check(!activateTarget({}), "empty target rejected");
    check(!openCodexThread(L"") && !openCodexThread(L"00000000-0000-0000-0000-00000000000/") &&
          !openCodexThread(L"00000000-0000-0000-0000-000000000000?source=test"), "unsafe thread IDs");
    check(!loadIcon({}, 24) && !loadIcon(terminal, 0), "no synthetic placeholder icon");
}

// Optional smoke check. Never print window titles, process IDs or user paths.
// No window activation or deep link is issued during inspection.
void inspectLocal() {
    const auto windows = enumerateTargets();
    std::cout << "Visible targets: " << windows.size() << '\n';
    std::cout << "Verified Codex handler: " << codexThreadHandlerAvailable() << '\n';
    for (const auto agent : {Agent::Codex, Agent::Claude, Agent::Antigravity}) {
        Target t;
        t.agent = agent;
        const bool installed = loadIcon(t, 32) && loadIcon(t, 64);
        size_t count = 0;
        for (const auto& window : windows) {
            if (window.agent != agent) continue;
            ++count;
            t = window;
        }
        const bool present = count > 0 && loadIcon(t, 32) && loadIcon(t, 64);
        std::cout << (agent == Agent::Codex ? "Codex" : agent == Agent::Claude ? "Claude" : "Antigravity")
                  << " windows=" << count << " nativeIcon=" << present
                  << " independentIcon=" << installed << '\n';
    }
}

// Run explicitly on a noninteractive desktop only. No third-party HWND is used.
void isolatedActivation() {
    BOOL receivingInput = TRUE;
    DWORD required = 0;
    const auto desktop = GetThreadDesktop(GetCurrentThreadId());
    check(GetUserObjectInformationW(desktop, UOI_IO, &receivingInput, sizeof(receivingInput),
                                    &required) && !receivingInput,
          "window test refused on an input desktop");
    FILETIME born{}, exited{}, kernel{}, user{};
    check(GetProcessTimes(GetCurrentProcess(), &born, &exited, &kernel, &user) != FALSE,
          "could not get test process identity");
    auto make = [born]() {
        Target t;
        t.hwnd = CreateWindowExW(0, L"STATIC", L"Mochi target test", WS_OVERLAPPEDWINDOW,
                                 5, 5, 300, 140, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
        check(t.hwnd != nullptr, "could not create isolated test window");
        t.pid = GetCurrentProcessId();
        t.created = (uint64_t(born.dwHighDateTime) << 32) | born.dwLowDateTime;
        ShowWindow(t.hwnd, SW_SHOWNORMAL);
        return t;
    };
    auto pump = [] {
        MSG m{};
        while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&m);
    };
    Target first = make(), second = make();
    pump();
    auto stale = first;
    ++stale.created;
    check(!activateTarget(stale), "stale process identity not rejected");
    stale = first;
    ++stale.pid;
    check(!activateTarget(stale), "stale PID not rejected");
    const bool allowsForeground = activateTarget(first);
    pump();
    // Non-input desktops often have no global foreground window. Verify
    // rejection in that case, then use test-local activation for setup only.
    if (!allowsForeground) {
        check(!GetForegroundWindow(), "unexpected rejection on a desktop with foreground access");
        std::cout << "No global foreground on this desktop. Checking rejection and restore.\n";
        SetActiveWindow(first.hwnd);
    }
    check(GetActiveWindow() == first.hwnd, "first window did not get local focus");
    ShowWindow(first.hwnd, SW_MINIMIZE);
    check(IsIconic(first.hwnd), "could not minimize first test window");
    check(activateTarget(second) == allowsForeground, "inconsistent second activation");
    pump();
    if (!allowsForeground) SetActiveWindow(second.hwnd);
    check(GetActiveWindow() == second.hwnd, "second test window did not get focus");
    ShowWindow(first.hwnd, SW_HIDE);
    check(!activateTarget(first), "hidden window accepted");
    pump();
    check(IsIconic(first.hwnd) && !(GetWindowLongPtrW(first.hwnd, GWL_STYLE) & WS_VISIBLE),
          "a hidden target must stay hidden");
    ShowWindow(first.hwnd, SW_SHOWMINNOACTIVE);
    check(IsIconic(first.hwnd), "target should still be minimized");
    check(activateTarget(first) == allowsForeground, "inconsistent minimized activation");
    pump();
    check(!IsIconic(first.hwnd), "failed to restore test window");
    if (allowsForeground) check(GetActiveWindow() == first.hwnd, "restored window did not get focus");
    DestroyWindow(first.hwnd);
    check(!activateTarget(first), "closed target not rejected");
    DestroyWindow(second.hwnd);
    std::cout << "Isolated minimize, restore, stale targets passed. Foreground=" << allowsForeground << '\n';
}
} // namespace

int main(int argc, char** argv) {
    try {
        matchWindows();
        if (argc == 2 && std::string_view(argv[1]) == "--inspect") inspectLocal();
        if (argc == 2 && std::string_view(argv[1]) == "--isolated") isolatedActivation();
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
    return 0;
}
