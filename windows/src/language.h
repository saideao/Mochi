#pragma once
#include <windows.h>
#include <filesystem>
#include <string>

namespace mochi {

enum class Language { System = 0, Chinese = 1, English = 2 };

inline bool useChinese(Language value, LANGID ui = GetUserDefaultUILanguage()) {
    return value == Language::Chinese ||
           (value == Language::System && PRIMARYLANGID(ui) == LANG_CHINESE);
}

inline Language loadLanguage(const std::wstring& settings) {
    if (!std::filesystem::path(settings).is_absolute()) return Language::System;
    // Profile integers silently turn some malformed values into zero. Only
    // accept a single decimal digit, and distinguish missing from explicit 0.
    auto read = [&](const wchar_t* key) {
        wchar_t value[8]{};
        const auto n = GetPrivateProfileStringW(L"Mochi", key, L"\x01", value, 8, settings.c_str());
        if (n == 1 && value[0] == L'\x01') return -1;
        if (n == 1 && value[0] >= L'0' && value[0] <= L'2') return int(value[0] - L'0');
        return -2;
    };
    const int current = read(L"language");
    if (current >= 0) return static_cast<Language>(current);
    if (current != -1) return Language::System;

    // In 0.1.0 each edition saved the boolean "show Chinese". Read the old
    // choice without touching the file. Conflicting preferences defer to Windows.
    const int cn = read(L"languageCN"), en = read(L"languageEN");
    if (cn < -1 || en < -1 || cn > 1 || en > 1 || (cn >= 0 && en >= 0 && cn != en))
        return Language::System;
    const int legacy = cn >= 0 ? cn : en;
    if (legacy == 1) return Language::Chinese;
    if (legacy == 0) return Language::English;
    return Language::System;
}

inline bool saveLanguage(const std::wstring& settings, Language value) {
    const std::filesystem::path path(settings);
    if (!path.is_absolute() || value < Language::System || value > Language::English)
        return false;
    std::error_code ec;
    std::filesystem::create_directories(path.parent_path(), ec);
    if (ec) return false;
    // System is an explicit choice and must continue to override legacy keys.
    const auto text = std::to_wstring(static_cast<int>(value));
    return WritePrivateProfileStringW(L"Mochi", L"language", text.c_str(), settings.c_str()) != FALSE;
}

} // namespace mochi
