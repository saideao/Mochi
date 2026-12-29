#pragma once
#include "model.h"
#include <shlobj.h>

namespace mochi {
inline Paths profilePaths() {
    namespace fs=std::filesystem;
    auto folder=[](REFKNOWNFOLDERID id) -> fs::path {
        PWSTR value=nullptr;
        if(FAILED(SHGetKnownFolderPath(id,KF_FLAG_DONT_VERIFY,nullptr,&value)))return {};
        fs::path path(value);
        CoTaskMemFree(value);
        return path;
    };
    auto config=[](const wchar_t* key,const fs::path& fallback){
        wchar_t buffer[32768];
        auto n=GetEnvironmentVariableW(key,buffer,32768);
        if(n&&n<32768&&fs::path(buffer).is_absolute())return fs::path(buffer).lexically_normal();
        return fallback;
    };
    auto home=folder(FOLDERID_Profile),local=folder(FOLDERID_LocalAppData);
    if(home.empty()||local.empty())return {};
    return {home,config(L"CODEX_HOME",home/L".codex"),config(L"CLAUDE_CONFIG_DIR",home/L".claude"),
            home/L".gemini",local/L"Mochi"};
}
}
