#pragma once

#include "model.h"
#include <cstdint>
#include <filesystem>
#include <memory>
#include <vector>

namespace mochi {

// Owned by the scanner thread. The UI receives value snapshots only.
class SessionReader {
public:
    explicit SessionReader(Paths paths);
    ~SessionReader();
    bool hasBacklog() const;
    std::vector<Session> scan(bool full,
                              const std::vector<std::filesystem::path>& changed,
                              int64_t now);

private:
    struct Index;
    std::unique_ptr<Index> index_;
};

} // namespace mochi
