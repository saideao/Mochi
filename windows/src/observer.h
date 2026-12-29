#pragma once
#include "model.h"
#include <functional>
#include <memory>

namespace mochi {

// Runs the callback on a private worker. Destroy this object before releasing
// the callback's owner. A full notification replaces any pending path hints.
class Observer final {
public:
    using Callback = std::function<void(bool, std::vector<std::filesystem::path>)>;
    Observer(Paths paths, Callback callback);
    ~Observer();
    Observer(const Observer&) = delete;
    Observer& operator=(const Observer&) = delete;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

int runHook(Agent agent, const Paths& paths);
bool hookEnabled(Agent agent, const Paths& paths);
bool configureHook(Agent agent, const Paths& paths, bool enabled, std::wstring& error);

} // namespace mochi
