#include "feed.h"

#include <windows.h>
#include <bcrypt.h>
#include <array>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string_view>

namespace {
using namespace mochi::feed;
void expect(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}
template<class Action> void rejects(Action action) {
    try {
        action();
    } catch (const std::runtime_error&) {
        return;
    }
    throw std::runtime_error("Invalid update was accepted");
}
std::string hex(const unsigned char* bytes, size_t size) {
    constexpr char alphabet[] = "0123456789abcdef";
    std::string text;
    for (size_t i = 0; i < size; ++i) {
        text += alphabet[bytes[i] >> 4];
        text += alphabet[bytes[i] & 15];
    }
    return text;
}

class TemporarySigner {
    std::unique_ptr<void, decltype(&BCryptDestroyKey)> key{nullptr, BCryptDestroyKey};
public:
    std::string publicKey;
    TemporarySigner() {
        BCRYPT_KEY_HANDLE handle{};
        expect(BCRYPT_SUCCESS(BCryptGenerateKeyPair(BCRYPT_ECDSA_P256_ALG_HANDLE, &handle, 256, 0)), "key generation");
        key.reset(handle);
        expect(BCRYPT_SUCCESS(BCryptFinalizeKeyPair(handle, 0)), "key finalization");
        unsigned char blob[sizeof(BCRYPT_ECCKEY_BLOB) + 64]{};
        ULONG count{};
        expect(BCRYPT_SUCCESS(BCryptExportKey(handle, nullptr, BCRYPT_ECCPUBLIC_BLOB, blob,
                                             sizeof(blob), &count, 0)) && count == sizeof(blob), "public export");
        publicKey = hex(blob + sizeof(BCRYPT_ECCKEY_BLOB), 64);
    }

    std::string sign(std::string message) const {
        unsigned char hash[32]{}, sig[64]{};
        ULONG count{};
        expect(BCRYPT_SUCCESS(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
               reinterpret_cast<PUCHAR>(message.data()), static_cast<ULONG>(message.size()),
               hash, sizeof(hash))), "signer hash");
        expect(BCRYPT_SUCCESS(BCryptSignHash(key.get(), nullptr, hash, sizeof(hash), sig,
               sizeof(sig), &count, 0)) && count == sizeof(sig), "signer signature");
        return hex(sig, count);
    }
};

std::string replace(std::string doc, std::string_view old, std::string_view value) {
    const auto pos = doc.find(old);
    expect(pos != std::string::npos, "fixture");
    doc.replace(pos, old.size(), value);
    return doc;
}

void offlineTests() {
    const TemporarySigner signer, wrong;
    const Bytes file{'a','b','c'};
    const auto hash = digest(file);
    expect(hash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256");
    expect(digest({}) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "empty SHA-256");
    expect(matches(file, hash) && !matches({}, hash) && !matches(file, "abc"), "artifact match");
    const std::string url = "https://example.invalid/releases/Mochi.exe?x=y%20z&v=5";
    auto manifest = [&](const std::string& version, const std::string& uri, const std::string& sha) {
        const auto signature = signer.sign("Mochi-Windows-x64\n" + version + "\n" + uri + "\n" + sha + "\n");
        return "{\"version\":\"" + version + "\",\"url\":\"" + uri +
            "\",\"sha256\":\"" + sha + "\",\"signature\":\"" + signature + "\"}";
    };
    const auto doc = manifest("1.10.3", url, hash);
    const auto release = parse(doc, signer.publicKey, "1.9.999");
    expect(release && release->url == url && release->version == "1.10.3" && release->sha256 == hash,
           "signed upgrade");
    expect(!parse(doc, signer.publicKey, "1.10.3") && !parse(doc, signer.publicKey, "2.0.0"), "no downgrade");
    rejects([&] { parse(doc, wrong.publicKey, "0.0.1"); });
    rejects([&] { parse(doc, std::string(128, '0'), "0.0.1"); });
    rejects([&] { parse(doc, "bad", "0.0.1"); });
    for (const auto& bad : {replace(doc, "1.10.3", "1.10.4"), replace(doc, "Mochi.exe", "Other.exe"),
                            replace(doc, hash, std::string(64, 'f')), doc.substr(0, doc.size() - 1),
                            replace(doc, "\"signature\":\"", "\"signature\":\"F"),
                            replace(doc, "{", "{\"version\":\"1.10.3\","),
                            replace(doc, "{", "{\"extra\":null,"),
                            replace(doc, "\"1.10.3\"", "123"), doc + '\0' + "garbage",
                            std::string(65537, ' '), std::string("[[[[]]]]")}) {
        rejects([&] { parse(bad, signer.publicKey, "2.0.0"); });
    }
    for (auto v : {"1.2", "1.2.3.4", "v1.2.3", "01.2.3", "1..2", "1.-1.2", "1.2.3-rc", "4294967296.0.0"}) {
        rejects([&] { parse(manifest(v, url, hash), signer.publicKey, "0.0.0"); });
    }
    for (auto u : {"http://example.invalid/Mochi.exe", "file:///Mochi.exe", "https:///Mochi.exe",
                   "https://user:pass@example.invalid/Mochi.exe", "https://@example.invalid/Mochi.exe",
                   "https://example.invalid/Mochi.exe#fragment", "https://example.invalid/Mo chi.exe",
                   "https://example.invalid/%xx", "https://example.invalid:0/Mochi.exe",
                   "https://example.invalid:65537/Mochi.exe", "https://example.invalid:443x/Mochi.exe"}) {
        rejects([&] { parse(manifest("1.2.3", u, hash), signer.publicKey, "0.0.0"); });
    }
    rejects([&] { parse(manifest("1.2.3", url, std::string(64, 'A')), signer.publicKey, "0.0.0"); });
    rejects([&] { parse(doc, signer.publicKey, "unknown"); });
}

Bytes readFile(const wchar_t* path, size_t limit) {
    std::ifstream input(std::filesystem::path(path), std::ios::binary | std::ios::ate);
    const std::streamoff length = input.tellg();
    expect(length > 0 && static_cast<size_t>(length) <= limit, "Invalid input file");
    Bytes data(static_cast<size_t>(length));
    input.seekg(0);
    expect(static_cast<bool>(input.read(reinterpret_cast<char*>(data.data()), length)), "File read failed");
    return data;
}
} // namespace

int wmain(int argc, wchar_t** argv) {
    try {
        if (argc == 5 && std::wstring_view(argv[1]) == L"--verify") {
            const auto data = readFile(argv[2], 64 * 1024);
            std::string key;
            for (auto c : std::wstring_view(argv[3])) {
                expect(c < 128, "Invalid key");
                key.push_back(static_cast<char>(c));
            }
            const auto release = parse({data.begin(), data.end()}, key, "0.0.0");
            expect(release && matches(readFile(argv[4], 64 * 1024 * 1024), release->sha256),
                   "Release hash mismatch or no upgrade");
            std::cout << "Verified " << release->version << '\n';
        } else {
            expect(argc == 1, "usage: feed_test --verify <manifest> <public key> <artifact>");
            offlineTests();
            std::cout << "Offline feed verification passed\n";
        }
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
    return 0;
}
