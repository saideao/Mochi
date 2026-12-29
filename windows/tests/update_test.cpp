#include "update.h"
#include "model.h"
#include <fstream>
#include <iostream>
#include <stdexcept>

namespace {
using namespace mochi;
namespace fs=std::filesystem;
void check(bool ok,const char* why){if(!ok)throw std::runtime_error(why);}
feed::Bytes read(const fs::path& path){
    std::ifstream src(path,std::ios::binary);
    return {std::istreambuf_iterator<char>(src),{}};
}
struct Fixture{
    fs::path dir=fs::temp_directory_path()/(L"Mochi update 中文 "+std::to_wstring(GetCurrentProcessId())+L"-"+std::to_wstring(nowMs()));
    Fixture(){check(fs::create_directory(dir),"temporary directory");}
    ~Fixture(){std::error_code ec;fs::remove_all(dir,ec);}
};
}
int main(int argc,char** argv)try{
    std::wstring image(32768,0);
    image.resize(GetModuleFileNameW(nullptr,image.data(),32768));
    fs::path exe=image;
    // The process being replaced and its successor are copies of this test.
    if(argc==2){
        if(exe.filename()!=L"Mochi.exe"||!fs::exists(exe.parent_path()/L"test-only"))return 1;
        if(std::string_view(argv[1])=="--updated"){
            std::ofstream(exe.parent_path()/L"restarted")<<"ok";
            return 0;
        }
        if(std::string_view(argv[1])!="--replace-fixture")return 1;
        auto bytes=read(exe.parent_path()/L"next");
        feed::Release sample{MOCHI_VERSION,"",feed::digest(bytes)};
        auto bad=sample;
        bad.sha256=std::string(64,'0');
        check(update::install(bad,bytes)==update::Install::Invalid,"reject hash mismatch");
        bad=sample;bad.version="1.2.3.4";
        check(update::install(bad,bytes)==update::Install::Invalid,"reject wrong file version");
        auto result=update::install(sample,bytes);
        if(result!=update::Install::Started)std::cerr<<"install status "<<int(result)<<"\n";
        check(result==update::Install::Started,"replace and restart a running fixture");
        return 0;
    }
    Fixture f;
    auto settings=(f.dir/L"settings.ini").wstring();
    auto now=nowMs();
    check(update::due(settings,now),"never checked");
    update::recordCheck(settings,now);
    check(!update::due(settings,now+86399999)&&update::due(settings,now+86400000)
        &&update::due(settings,now-1000),"daily schedule and clock changes");
    auto copy=f.dir/L"Mochi.exe";
    fs::copy_file(exe,copy);
    fs::copy_file(exe,f.dir/L"next");
    std::ofstream(f.dir/L"next",std::ios::app|std::ios::binary)<<"new build";
    std::ofstream(f.dir/L"test-only")<<"temporary";
    auto command=L"\""+copy.wstring()+L"\" --replace-fixture";
    STARTUPINFOW startup{};startup.cb=sizeof(startup);PROCESS_INFORMATION proc{};
    check(CreateProcessW(copy.c_str(),command.data(),nullptr,nullptr,FALSE,CREATE_NO_WINDOW,
                         nullptr,f.dir.c_str(),&startup,&proc)!=FALSE,"start test fixture");
    CloseHandle(proc.hThread);
    DWORD code=1;
    WaitForSingleObject(proc.hProcess,15000);
    GetExitCodeProcess(proc.hProcess,&code);CloseHandle(proc.hProcess);
    check(code==0,"fixture replacement");
    for(int i=0;i<200&&!fs::exists(f.dir/L"restarted");++i)Sleep(25);
    check(fs::exists(f.dir/L"restarted")&&read(copy)==read(f.dir/L"next"),"successor started");
    int saved=0;
    for(auto& p:fs::directory_iterator(f.dir))if(p.path().extension()==L".bak"&&read(p.path())==read(exe))++saved;
    check(saved==1,"untouched previous executable");
    std::cout<<"Update tests passed\n";
    return 0;
}catch(const std::exception& e){std::cerr<<e.what()<<"\n";return 1;}
