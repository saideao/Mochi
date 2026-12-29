#include "feed.h"
#include <windows.h>
#include <bcrypt.h>
#include <winhttp.h>
#include <nlohmann/json.hpp>
#include <array>
#include <charconv>
#include <cstring>
#include <limits>
#include <memory>
#include <span>
#include <stdexcept>
#include <string_view>

namespace mochi::feed {
namespace {
using View = std::string_view;
using Json = nlohmann::json;
using Hash = std::array<unsigned char, 32>;
constexpr size_t manifestLimit = 64 * 1024;
constexpr size_t artifactLimit = 64 * 1024 * 1024;
constexpr size_t urlLimit = 16 * 1024;
constexpr View hex = "0123456789abcdef";

void require(bool ok, const char* message = "Invalid update manifest") {
    if (!ok) throw std::runtime_error(message);
}

template<class T> T decimal(View field) {
    T value{};
    require(!field.empty());
    const auto [ptr, error] = std::from_chars(field.data(), field.data() + field.size(), value);
    require(error == std::errc{} && ptr == field.data() + field.size());
    return value;
}

std::array<unsigned, 3> version(View text) {
    std::array<unsigned, 3> numbers{};
    for (size_t i = 0; i < numbers.size(); ++i) {
        const auto end = text.find('.');
        require((i == 2) == (end == View::npos));
        const auto part = text.substr(0, end);
        require(part.size() == 1 || !part.starts_with('0'));
        numbers[i] = decimal<unsigned>(part);
        if (end != View::npos) text.remove_prefix(end + 1);
    }
    return numbers;
}

bool lowerHex(View field, size_t n) {
    return field.size() == n && field.find_first_not_of(hex) == View::npos;
}

std::array<unsigned char, 64> decode(View text) {
    std::array<unsigned char, 64> out{};
    require(text.size() == 2 * out.size());
    for (size_t i = 0; i < out.size(); ++i) {
        const auto p = text.data() + 2 * i;
        const auto [end, error] = std::from_chars(p, p + 2, out[i], 16);
        require(error == std::errc{} && end == p + 2);
    }
    return out;
}

Hash sha256(std::span<const unsigned char> data) {
    Hash result{};
    require(data.size() <= std::numeric_limits<ULONG>::max() &&
            BCRYPT_SUCCESS(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
                const_cast<PUCHAR>(data.data()), static_cast<ULONG>(data.size()),
                result.data(), static_cast<ULONG>(result.size()))), "Update SHA-256 failed");
    return result;
}

void verify(const Release& release, View signature, View publicKey) {
    require(lowerHex(signature, 128));
    auto sig = decode(signature);
    const auto point = decode(publicKey);
    BCRYPT_ECCKEY_BLOB header{BCRYPT_ECDSA_PUBLIC_P256_MAGIC, 32};
    std::array<unsigned char, sizeof(header) + 64> blob{};
    std::memcpy(blob.data(), &header, sizeof(header));
    std::memcpy(blob.data() + sizeof(header), point.data(), point.size());
    BCRYPT_KEY_HANDLE raw = nullptr;
    require(BCRYPT_SUCCESS(BCryptImportKeyPair(BCRYPT_ECDSA_P256_ALG_HANDLE, nullptr,
                BCRYPT_ECCPUBLIC_BLOB, &raw, blob.data(), static_cast<ULONG>(blob.size()), 0)),
            "Invalid update public key");
    std::unique_ptr<void, decltype(&BCryptDestroyKey)> key(raw, BCryptDestroyKey);
    const auto message = "Mochi-Windows-x64\n" + release.version + "\n" + release.url +
                         "\n" + release.sha256 + "\n";
    auto hash = sha256({reinterpret_cast<const unsigned char*>(message.data()), message.size()});
    require(BCRYPT_SUCCESS(BCryptVerifySignature(key.get(), nullptr, hash.data(),
                static_cast<ULONG>(hash.size()), sig.data(), static_cast<ULONG>(sig.size()), 0)),
            "Update signature verification failed");
}

struct Address {
    std::wstring host, path;
    INTERNET_PORT port;
};

// Request targets are already URI-encoded. Keep the exact query string of
// signed CDN redirects, but reject userinfo, fragments and ambiguous separators.
Address address(View uri) {
    constexpr auto invalid = "Invalid update URL";
    require(uri.size() <= urlLimit && uri.starts_with("https://") &&
            uri.find_first_of("\\#\"<>^{}|") == View::npos, invalid);
    const auto stop = uri.find_first_of("/?", 8);
    const auto authority = uri.substr(8, stop == View::npos ? View::npos : stop - 8);
    require(!authority.empty() && authority.find_first_of("@%") == View::npos &&
            !authority.ends_with(':'), invalid);
    const auto colon = authority.rfind(':');
    if (colon != View::npos && !authority.ends_with(']')) {
        const auto port = decimal<unsigned>(authority.substr(colon + 1));
        require(port > 0 && port <= 65535, invalid);
    }
    for (size_t i = 0; i < uri.size(); ++i) {
        require(uri[i] > 32 && uri[i] < 127, invalid);
        if (uri[i] != '%') continue;
        const auto code = uri.substr(i + 1, 2);
        require(code.size() == 2 && code.find_first_not_of("0123456789abcdefABCDEF") == View::npos, invalid);
        i += 2;
    }
    std::wstring wide(uri.begin(), uri.end());
    URL_COMPONENTS parts{};
    parts.dwStructSize = sizeof(parts);
    parts.dwHostNameLength = parts.dwUrlPathLength = parts.dwExtraInfoLength = DWORD(-1);
    require(WinHttpCrackUrl(wide.c_str(), static_cast<DWORD>(wide.size()), ICU_REJECT_USERPWD, &parts)
            && parts.nScheme == INTERNET_SCHEME_HTTPS && parts.dwHostNameLength && parts.nPort, invalid);
    Address out{{parts.lpszHostName, parts.dwHostNameLength}, L"/", parts.nPort};
    if (parts.dwUrlPathLength) out.path.assign(parts.lpszUrlPath, parts.dwUrlPathLength);
    if (parts.dwExtraInfoLength) out.path.append(parts.lpszExtraInfo, parts.dwExtraInfoLength);
    return out;
}

constexpr auto httpError = "Update request failed";
using Http = std::unique_ptr<void, decltype(&WinHttpCloseHandle)>;
Http owned(HINTERNET handle) {
    require(handle != nullptr, httpError);
    return {handle, WinHttpCloseHandle};
}
void option(HINTERNET h, DWORD name, DWORD value) {
    require(WinHttpSetOption(h, name, &value, sizeof(value)) != FALSE, httpError);
}

std::string responseHeader(HINTERNET request, DWORD field) {
    DWORD size = 0;
    if (!WinHttpQueryHeaders(request, field, nullptr, nullptr, &size, nullptr)) {
        const DWORD error = GetLastError();
        if (error == ERROR_WINHTTP_HEADER_NOT_FOUND) return {};
        require(error == ERROR_INSUFFICIENT_BUFFER, httpError);
    }
    require(size && size <= (urlLimit + 1) * sizeof(wchar_t), httpError);
    std::wstring text(size / sizeof(wchar_t), 0);
    require(WinHttpQueryHeaders(request, field, nullptr, text.data(), &size, nullptr) != FALSE, httpError);
    text.resize(size / sizeof(wchar_t));
    std::string result;
    result.reserve(text.size());
    for (auto c : text) {
        require(c > 0 && c < 127, httpError);
        result.push_back(static_cast<char>(c));
    }
    return result;
}

Bytes fetch(std::string uri, size_t limit) {
    auto target = address(uri);
    auto session = owned(WinHttpOpen(L"Mochi-Windows-Updater", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                     nullptr, nullptr, 0));
    require(WinHttpSetTimeouts(session.get(), 5000, 7000, 7000, 12000) != FALSE, httpError);
    option(session.get(), WINHTTP_OPTION_SECURE_PROTOCOLS,
           WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3);
    option(session.get(), WINHTTP_OPTION_CONNECT_RETRIES, 1);
    const auto deadline = GetTickCount64() + (limit == manifestLimit ? 30000 : 180000);
    for (unsigned hops = 0; ; ++hops) {
        require(GetTickCount64() < deadline, httpError);
        auto connection = owned(WinHttpConnect(session.get(), target.host.c_str(), target.port, 0));
        auto request = owned(WinHttpOpenRequest(connection.get(), L"GET", target.path.c_str(),
                  nullptr, nullptr, nullptr, WINHTTP_FLAG_SECURE | WINHTTP_FLAG_ESCAPE_DISABLE));
        const auto req = request.get();
        option(req, WINHTTP_OPTION_AUTOLOGON_POLICY, WINHTTP_AUTOLOGON_SECURITY_LEVEL_HIGH);
        option(req, WINHTTP_OPTION_DISABLE_FEATURE, WINHTTP_DISABLE_AUTHENTICATION |
               WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_REDIRECTS);
        require(WinHttpSendRequest(req, nullptr, 0, nullptr, 0, 0, 0) &&
                WinHttpReceiveResponse(req, nullptr), httpError);
        DWORD status = 0, length = sizeof(status);
        require(WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                     nullptr, &status, &length, nullptr) != FALSE, httpError);
        if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
            require(hops < 5, "Too many update redirects");
            auto next = responseHeader(req, WINHTTP_QUERY_LOCATION);
            if (next.starts_with('/') && !next.starts_with("//"))
                next = uri.substr(0, uri.find_first_of("/?", 8)) + next;
            target = address(next);
            uri = std::move(next);
            continue;
        }
        require(status == 200, httpError);
        const auto header = responseHeader(req, WINHTTP_QUERY_CONTENT_LENGTH);
        const size_t expected = header.empty() ? 0 : decimal<size_t>(header);
        require(expected <= limit && (header.empty() || expected != 0), "Invalid update size");
        Bytes data;
        data.reserve(expected);
        std::array<unsigned char, 32 * 1024> block{};
        for (;;) {
            DWORD received = 0;
            require(GetTickCount64() < deadline &&
                    WinHttpReadData(req, block.data(), static_cast<DWORD>(block.size()), &received), httpError);
            if (!received) break;
            require(received <= limit - data.size(), "Update response too large");
            data.insert(data.end(), block.data(), block.data() + received);
        }
        require(!data.empty() && (!expected || expected == data.size()), "Incomplete update response");
        return data;
    }
}
} // namespace

std::string digest(const Bytes& data) {
    std::string result;
    result.reserve(64);
    for (const auto b : sha256(data)) {
        result += hex[b >> 4];
        result += hex[b & 15];
    }
    return result;
}

bool matches(const Bytes& data, const std::string& hash) {
    return lowerHex(hash, 64) && digest(data) == hash;
}

std::optional<Release> parse(const std::string& json, const std::string& publicKey,
                             const std::string& current) {
    require(json.size() <= manifestLimit && json.find('\0') == std::string::npos);
    // Enforce a flat four-key object, including duplicate keys that an
    // ordinary JSON conversion would silently overwrite.
    unsigned keys = 0;
    Json doc;
    try {
        doc = Json::parse(json, [&keys](int depth, Json::parse_event_t event, Json&) {
            require(depth <= 1);
            if (event == Json::parse_event_t::key) require(++keys <= 4);
            return true;
        });
    } catch (const Json::exception&) {
        throw std::runtime_error("Malformed update manifest");
    }
    require(doc.is_object() && keys == 4 && doc.size() == 4);
    for (auto name : {"version", "url", "sha256", "signature"})
        require(doc.contains(name) && doc[name].is_string());
    Release release{doc["version"].get<std::string>(), doc["url"].get<std::string>(),
                    doc["sha256"].get<std::string>()};
    const auto next = version(release.version);
    const auto installed = version(current);
    address(release.url);
    require(lowerHex(release.sha256, 64));
    verify(release, doc["signature"].get_ref<const std::string&>(), publicKey);
    if (next <= installed) return std::nullopt;
    return release;
}

std::optional<Release> check(const std::string& endpoint, const std::string& publicKey,
                             const std::string& current) {
    decode(publicKey);
    version(current);
    auto data = fetch(endpoint, manifestLimit);
    return parse({data.begin(), data.end()}, publicKey, current);
}

Bytes download(const Release& release) {
    require(lowerHex(release.sha256, 64));
    auto data = fetch(release.url, artifactLimit);
    require(matches(data, release.sha256), "Update artifact hash mismatch");
    return data;
}
} // namespace mochi::feed
