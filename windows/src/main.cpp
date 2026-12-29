#include "app.h"
#include "observer.h"
#include "paths.h"
#include "language.h"
#include <shellapi.h>
#include <memory>
#include <string_view>

int WINAPI wWinMain(HINSTANCE,HINSTANCE,PWSTR,int) {
    using namespace mochi;
    int argc=0;
    auto args=CommandLineToArgvW(GetCommandLineW(),&argc);
    if(!args)return 1;
    std::unique_ptr<wchar_t*,decltype(&LocalFree)> release(args,&LocalFree);
    bool preview=false,background=false;
    const bool hook=argc>=2 && std::wstring_view(args[1])==L"--hook";
    bool updated=false;
    try {
        auto paths=profilePaths();
        if(paths.home.empty())return hook?0:1;
        if(hook){
            if(argc!=3)return 0;
            std::wstring_view name=args[2];
            if(name==L"codex")return runHook(Agent::Codex,paths);
            if(name==L"claude")return runHook(Agent::Claude,paths);
            if(name==L"antigravity")return runHook(Agent::Antigravity,paths);
            return 0;
        }
        std::optional<bool> language;
        for(int i=1;i<argc;++i){
            std::wstring_view option=args[i];
            if(option==L"--preview")preview=true;
            else if(option==L"--background")background=true;
            else if(option==L"--updated")updated=true;
            else if(option==L"--zh")language=true;
            else if(option==L"--en")language=false;
            else return 2;
        }
        return runApp(paths,preview,background,language,updated);
    }catch(...) {
        if(!hook)MessageBoxW(nullptr,useChinese(Language::System)?L"无法启动 Mochi，请检查用户目录。":L"Mochi couldn't start. Check your profile folders.",L"Mochi",MB_ICONERROR);
        return hook?0:1;
    }
}
