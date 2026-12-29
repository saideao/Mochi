#pragma once
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <string>
#include <type_traits>
#include <vector>

namespace mochi {
enum class Agent { Codex, Claude, Antigravity, Unknown };
enum class Status { Idle, Working, Done, Maybe, Question, Approval };
enum class Origin { Unknown, Desktop, Terminal, Editor };
struct Paths {
    // Configuration directories, not the sessions/projects subdirectories.
    std::filesystem::path home, codex, claude, gemini, data;
};
struct Session {
    Agent agent = Agent::Unknown;
    std::wstring id, cwd;
    Status status = Status::Idle;
    int64_t since = 0; // Unix milliseconds
    Origin origin = Origin::Unknown;
    DWORD pid = 0;
    std::wstring host;
    bool prompt = false;
    bool operator==(const Session&) const = default;
};
struct Target {
    HWND hwnd = nullptr;
    DWORD pid = 0;
    uint64_t created = 0; // FILETIME
    Agent agent = Agent::Unknown; // Unknown for terminal and editor hosts
    Origin origin = Origin::Unknown;
    std::wstring title, name, exe;
    bool operator==(const Target&) const = default;
};
using Icon = std::shared_ptr<std::remove_pointer_t<HICON>>;
inline int64_t nowMs() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
}
} // namespace mochi
