#include "language.h"
#include <iostream>
#include <stdexcept>

namespace fs = std::filesystem;
using namespace mochi;

namespace {
void check(bool result, const char* label) {
    if (!result) throw std::runtime_error(label);
}

void verify(const fs::path& root) {
    constexpr auto sys = Language::System, cn = Language::Chinese, en = Language::English;
    check(useChinese(sys, 0x0804) && useChinese(sys, 0x0404) && useChinese(sys, 0x0c04),
          "Chinese display languages");
    check(!useChinese(sys, 0x0409) && !useChinese(sys, 0x0411), "other display languages");
    check(useChinese(cn, 0x0409) && !useChinese(en, 0x0804), "manual choices override the OS");
    check(useChinese(sys) == (PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_CHINESE),
          "default UI language");

    const auto path = root / L"语言 settings" / L"settings.ini";
    const auto file = path.wstring();
    check(loadLanguage(file) == sys && !fs::exists(path.parent_path()), "no side effects on first read");
    check(saveLanguage(file, en) && loadLanguage(file) == en, "create missing parent");
    check(saveLanguage(file, cn) && loadLanguage(file) == cn, "persist new language");
    auto put = [&](const wchar_t* key, const wchar_t* text) {
        check(WritePrivateProfileStringW(L"Mochi", key, text, file.c_str()) != FALSE, "write fixture");
    };
    put(L"language", nullptr);
    put(L"languageCN", L"0");
    const auto length = fs::file_size(path);
    check(loadLanguage(file) == en && fs::file_size(path) == length, "old CN setting was English");
    put(L"languageEN", L"1");
    check(loadLanguage(file) == sys, "legacy conflict");
    put(L"languageCN", nullptr);
    check(loadLanguage(file) == cn, "old EN setting was Chinese");
    put(L"languageCN", L"1");
    check(loadLanguage(file) == cn, "legacy agreement");
    put(L"show0", L"0");
    check(saveLanguage(file, sys) && loadLanguage(file) == sys, "system beats old choices");
    check(GetPrivateProfileIntW(L"Mochi", L"show0", 1, file.c_str()) == 0, "other settings retained");
    check(saveLanguage(file, en) && loadLanguage(file) == en, "new English beats old Chinese");
    put(L"language", L"2oops");
    check(loadLanguage(file) == sys, "corrupt value");
    put(L"language", nullptr);
    put(L"languageEN", L"2");
    check(loadLanguage(file) == sys, "legacy values must be boolean");
    check(!saveLanguage((path / L"invalid.ini").wstring(), cn), "invalid parent");
}
} // namespace

int main() {
    try {
        const auto root = fs::temp_directory_path() / (L"Mochi-language-" +
            std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(GetTickCount64()));
        check(fs::create_directory(root), "create unique directory");
        verify(root);
        fs::remove_all(root);
        std::cout << "Language tests passed\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
