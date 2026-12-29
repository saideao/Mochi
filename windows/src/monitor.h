#pragma once
#include "presentation.h"
#include <condition_variable>
#include <mutex>
#include <thread>

namespace mochi {
constexpr UINT WM_SNAPSHOT = WM_APP + 1;
struct Snapshot {
    std::vector<Row> rows;
    std::vector<Target> windows;
    bool error = false;
};
class Monitor {
    HWND window;
    Paths paths;
    bool preview;
    std::mutex mutex;
    std::condition_variable wake;
    bool stopping=false, refresh=true, fullScan=true, posted=false;
    std::vector<std::filesystem::path> changed;
    Snapshot result;
    std::wstring chosen;
    int64_t chosenSince=0;
    std::thread thread;
    void run();
    void publish(Snapshot snapshot);
public:
    Monitor(HWND target, Paths config, bool sample);
    ~Monitor();
    void request(bool full=false, std::wstring focus={}, int64_t since=0);
    Snapshot take();
};
}
