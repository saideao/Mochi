#pragma once
#include <optional>
#include <string>
#include <vector>

namespace mochi::feed {
using Bytes = std::vector<unsigned char>;
struct Release {
    std::string version, url, sha256;
};

// A verified current or older release returns nullopt. All errors throw.
// The public key is P-256 X || Y, without a point-format prefix.
std::optional<Release> parse(const std::string& json, const std::string& publicKey,
                             const std::string& current);
std::optional<Release> check(const std::string& endpoint, const std::string& publicKey,
                             const std::string& current);
// Pass only a Release returned by check/parse. The artifact hash is checked here.
Bytes download(const Release&);
bool matches(const Bytes&, const std::string& sha256);
std::string digest(const Bytes&);
} // namespace mochi::feed
