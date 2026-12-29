#include "targets.h"

#include <appmodel.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlwapi.h>
#include <algorithm>
#include <iterator>
#include <string_view>
#include <utility>

#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "shlwapi.lib")
#pragma comment(lib, "user32.lib")

namespace mochi {
namespace {
using View = std::wstring_view;
namespace fs = std::filesystem;
constexpr wchar_t codexFamily[] = L"OpenAI.Codex_2p2nqsd0c76g0";
constexpr wchar_t claudeFamily[] = L"Claude_pzs8sxrjxfjjc";

bool same(View a, View b) {
    if (a.size() != b.size()) return false;
    if (a.empty()) return true;
    return CompareStringOrdinal(a.data(), static_cast<int>(a.size()), b.data(),
                                static_cast<int>(b.size()), TRUE) == CSTR_EQUAL;
}

View leaf(View path) {
    while (!path.empty() && (path.back() == L'\\' || path.back() == L'/')) path.remove_suffix(1);
    return path.substr(path.find_last_of(L"\\/") + 1);
}

bool nameChar(wchar_t c) {
    WORD flags = 0;
    return c == L'_' || c == L'-' || c == L'.' ||
           (GetStringTypeW(CT_CTYPE1, &c, 1, &flags) && (flags & (C1_ALPHA | C1_DIGIT)));
}

bool mentions(View title, View project) {
    if (project.empty() || project.back() == L':' || project.size() > title.size()) return false;
    const size_t last = title.size() - project.size();
    for (size_t i = 0; i <= last; ++i) {
        if (i && nameChar(title[i - 1])) continue;
        if (i < last && nameChar(title[i + project.size()])) continue;
        if (same(title.substr(i, project.size()), project)) return true;
    }
    return false;
}

using Process = std::unique_ptr<std::remove_pointer_t<HANDLE>, decltype(&CloseHandle)>;

uint64_t createdAt(HANDLE process) {
    FILETIME start{}, exit{}, kernel{}, user{};
    if (!GetProcessTimes(process, &start, &exit, &kernel, &user)) return 0;
    return (uint64_t(start.dwHighDateTime) << 32) | start.dwLowDateTime;
}

std::wstring familyOf(HANDLE process) {
    wchar_t family[PACKAGE_FAMILY_NAME_MAX_LENGTH]{};
    UINT32 count = static_cast<UINT32>(std::size(family));
    if (GetPackageFamilyName(process, &count, family) == ERROR_SUCCESS) return family;
    return {};
}

bool identify(Target& t, HANDLE process) {
    const auto file = leaf(t.exe);
    if ((same(file, L"ChatGPT.exe") || same(file, L"Codex.exe")) &&
        same(familyOf(process), codexFamily) &&
        !same(fs::path(t.exe).parent_path().filename().native(), L"resources")) {
        t.name = L"Codex";
        t.agent = Agent::Codex;
    } else if (same(file, L"Claude.exe")) {
        // Desktop and CLI can both be called claude.exe.
        const auto parent = fs::path(t.exe).parent_path();
        if (!same(familyOf(process), claudeFamily) &&
            !same(parent.filename().native(), L"Claude") &&
            !(parent.filename().native().starts_with(L"app-") &&
              same(parent.parent_path().filename().native(), L"Claude"))) return false;
        t.name = L"Claude";
        t.agent = Agent::Claude;
    } else if (same(file, L"Antigravity.exe")) {
        t.name = L"Antigravity";
        t.agent = Agent::Antigravity;
    } else {
        struct Host { View file, name; Origin origin; };
        static constexpr Host hosts[] = {
            {L"WindowsTerminal.exe", L"Windows Terminal", Origin::Terminal},
            {L"conhost.exe", L"Console", Origin::Terminal},
            {L"OpenConsole.exe", L"Console", Origin::Terminal},
            {L"wezterm-gui.exe", L"WezTerm", Origin::Terminal},
            {L"mintty.exe", L"MinTTY", Origin::Terminal},
            {L"Alacritty.exe", L"Alacritty", Origin::Terminal},
            {L"Code.exe", L"Visual Studio Code", Origin::Editor},
            {L"Code - Insiders.exe", L"VS Code Insiders", Origin::Editor},
            {L"Cursor.exe", L"Cursor", Origin::Editor},
            {L"Windsurf.exe", L"Windsurf", Origin::Editor},
        };
        for (const auto& host : hosts) {
            if (!same(file, host.file)) continue;
            t.name = host.name;
            t.origin = host.origin;
            return true;
        }
        return false;
    }
    t.origin = Origin::Desktop;
    return true;
}

bool isCandidateWindow(HWND window) {
    // Only unowned top-level windows can be targets. Check their own show
    // state, independently of whether the desktop itself is receiving input.
    const auto style = GetWindowLongPtrW(window, GWL_STYLE);
    if (!(style & WS_VISIBLE) || (style & WS_CHILD) || GetWindow(window, GW_OWNER)) return false;
    if (GetWindowLongPtrW(window, GWL_EXSTYLE) & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) return false;
    DWORD cloaked = 0;
    return FAILED(DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) || !cloaked;
}

BOOL CALLBACK collect(HWND window, LPARAM data) {
    if (!isCandidateWindow(window)) return TRUE;
    Target t;
    t.hwnd = window;
    GetWindowThreadProcessId(window, &t.pid);
    if (!t.pid || t.pid == GetCurrentProcessId()) return TRUE;
    Process process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, t.pid), CloseHandle);
    if (!process || !(t.created = createdAt(process.get()))) return TRUE;
    t.exe.resize(512);
    DWORD length = static_cast<DWORD>(t.exe.size());
    if (!QueryFullProcessImageNameW(process.get(), 0, t.exe.data(), &length)) {
        if (GetLastError() != ERROR_INSUFFICIENT_BUFFER) return TRUE;
        t.exe.resize(32768);
        length = static_cast<DWORD>(t.exe.size());
        if (!QueryFullProcessImageNameW(process.get(), 0, t.exe.data(), &length)) return TRUE;
    }
    t.exe.resize(length);
    if (!identify(t, process.get())) return TRUE;
    wchar_t title[1024]{};
    GetWindowTextW(window, title, static_cast<int>(std::size(title)));
    t.title = title;
    reinterpret_cast<std::vector<Target>*>(data)->push_back(std::move(t));
    return TRUE;
}

bool fits(const Session& s, const Target& t) {
    if (!t.hwnd || s.agent == Agent::Unknown || t.origin == Origin::Unknown) return false;
    if (s.pid && s.pid != t.pid) return false;
    if (!s.host.empty() && !same(leaf(s.host), leaf(t.exe)) && !same(s.host, t.name)) return false;
    // A PID can be reused. A host born after the hook event cannot own it.
    if (s.pid && s.since > 0 && t.created &&
        static_cast<int64_t>(t.created / 10000) - 11644473600000LL > s.since) return false;
    const bool identified = s.pid || !s.host.empty();
    if (t.origin == Origin::Desktop) {
        return t.agent == s.agent &&
               (s.origin == Origin::Desktop || (s.origin == Origin::Unknown && identified));
    }
    if (s.origin == Origin::Desktop) return false;
    if (s.origin == Origin::Unknown) return identified;
    // A CLI in an editor's integrated terminal may report a terminal origin.
    return s.origin == t.origin || (identified && s.origin == Origin::Terminal && t.origin == Origin::Editor);
}

// Resolve the installed agent, independently of where a CLI is running.
fs::path packagedApp(const wchar_t* family, const wchar_t* executable) {
    UINT32 count = 0, length = 0;
    if (GetPackagesByPackageFamily(family, &count, nullptr, &length, nullptr)
            != ERROR_INSUFFICIENT_BUFFER || !count) return {};
    std::vector<wchar_t*> names(count);
    std::vector<wchar_t> strings(length);
    if (GetPackagesByPackageFamily(family, &count, names.data(), &length, strings.data())
            != ERROR_SUCCESS) return {};
    for (UINT32 i = 0; i < count; ++i) {
        UINT32 n = 0;
        if (GetPackagePathByFullName(names[i], &n, nullptr) != ERROR_INSUFFICIENT_BUFFER) continue;
        std::vector<wchar_t> path(n);
        if (GetPackagePathByFullName(names[i], &n, path.data()) != ERROR_SUCCESS) continue;
        auto result = fs::path(path.data()) / L"app" / executable;
        if (GetFileAttributesW(result.c_str()) != INVALID_FILE_ATTRIBUTES) return result;
    }
    return {};
}

fs::path iconSource(const Target& t) {
    if (t.agent == Agent::Unknown || (t.origin == Origin::Desktop && !t.exe.empty())) return t.exe;
    if (t.agent == Agent::Codex) return packagedApp(codexFamily, L"ChatGPT.exe");
    if (t.agent == Agent::Claude) return packagedApp(claudeFamily, L"Claude.exe");
    if (t.agent == Agent::Antigravity) {
        wchar_t local[MAX_PATH]{};
        DWORD length = GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
        if (length && length < MAX_PATH)
            return fs::path(local) / L"Programs" / L"Antigravity" / L"Antigravity.exe";
    }
    return {};
}

bool threadId(View id) {
    if (id.size() != 36) return false;
    for (size_t i = 0; i < id.size(); ++i) {
        const auto c = id[i];
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (c != L'-') return false;
        } else if (!(c >= L'0' && c <= L'9') && !(c >= L'a' && c <= L'f') &&
                   !(c >= L'A' && c <= L'F')) return false;
    }
    return true;
}
} // namespace

std::vector<Target> enumerateTargets() {
    std::vector<Target> result;
    EnumWindows(collect, reinterpret_cast<LPARAM>(&result));
    return result;
}

std::vector<Target> candidates(const Session& session, const std::vector<Target>& windows) {
    std::vector<Target> eligible, matches;
    const auto project = leaf(session.cwd);
    for (const auto& t : windows) {
        if (!fits(session, t)) continue;
        eligible.push_back(t);
        if (mentions(t.title, project)) matches.push_back(t);
    }
    if (matches.size() == 1) return matches;
    return eligible;
}

bool directMatch(const Session& s, const Target& t) {
    // A lone terminal may be unrelated to a CLI that has already exited.
    return fits(s,t) && (t.origin==Origin::Desktop || s.pid || mentions(t.title,leaf(s.cwd)));
}

bool activateTarget(const Target& t) {
    if (!t.hwnd || !t.created || !t.pid || !isCandidateWindow(t.hwnd)) return false;
    DWORD pid = 0;
    GetWindowThreadProcessId(t.hwnd, &pid);
    if (pid != t.pid) return false;
    Process process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid), CloseHandle);
    if (!process || createdAt(process.get()) != t.created) return false;
    if (IsIconic(t.hwnd)) ShowWindowAsync(t.hwnd, SW_RESTORE);
    if (SetForegroundWindow(t.hwnd) || GetForegroundWindow() == t.hwnd) return true;
    FLASHWINFO flash{sizeof(FLASHWINFO), t.hwnd, FLASHW_TRAY, 2, 0};
    FlashWindowEx(&flash);
    return false;
}

bool codexThreadHandlerAvailable() {
    wchar_t handler[APPLICATION_USER_MODEL_ID_MAX_LENGTH]{};
    DWORD count = static_cast<DWORD>(std::size(handler));
    return AssocQueryStringW(ASSOCF_IS_PROTOCOL, ASSOCSTR_APPID, L"codex", nullptr, handler, &count)
            == S_OK && same(handler, L"OpenAI.Codex_2p2nqsd0c76g0!App");
}

bool openCodexThread(const std::wstring& id) {
    if (!threadId(id) || !codexThreadHandlerAvailable()) return false;
    const std::wstring uri = L"codex://threads/" + id;
    SHELLEXECUTEINFOW action{};
    action.cbSize = sizeof(action);
    action.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
    action.lpVerb = L"open";
    action.lpFile = uri.c_str();
    action.nShow = SW_SHOWNORMAL;
    return ShellExecuteExW(&action) != FALSE;
}

Icon loadIcon(const Target& t, int size) {
    if (size < 1 || size > 256) return {};
    const auto source = iconSource(t);
    if (source.empty()) return {};
    HICON icon = nullptr;
    if (t.agent == Agent::Codex) {
        auto original = source.parent_path() / L"resources" / L"icon-chatgpt.ico";
        icon = static_cast<HICON>(LoadImageW(nullptr, original.c_str(), IMAGE_ICON, size, size, LR_LOADFROMFILE));
    }
    if (!icon) {
        const auto count = PrivateExtractIconsW(source.c_str(), 0, size, size, &icon, nullptr, 1, 0);
        if (count != 1 || !icon) return {};
    }
    return Icon(icon, DestroyIcon);
}
} // namespace mochi
