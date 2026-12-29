#include "update.h"
#include "model.h"
#include <algorithm>
#include <array>
#include <charconv>
#include <winver.h>

namespace mochi::update {
namespace fs=std::filesystem;
namespace {
constexpr int64_t day=86400000;
struct File{
    HANDLE h;
    explicit File(HANDLE handle):h(handle){}
    ~File(){close();}
    void close(){if(h!=INVALID_HANDLE_VALUE)CloseHandle(h);h=INVALID_HANDLE_VALUE;}
    File(const File&)=delete;
    File& operator=(const File&)=delete;
};
bool versionMatches(const fs::path& path,const std::string& version) {
    DWORD ignored=0;
    auto size=GetFileVersionInfoSizeW(path.c_str(),&ignored);
    if(!size||size>1024*1024)return false;
    std::vector<unsigned char> buf(size);
    if(!GetFileVersionInfoW(path.c_str(),0,size,buf.data()))return false;
    VS_FIXEDFILEINFO* info=nullptr;
    UINT n=0;
    if(!VerQueryValueW(buf.data(),L"\\",reinterpret_cast<void**>(&info),&n) ||
        n<sizeof(*info)||info->dwSignature!=VS_FFI_SIGNATURE||info->dwFileType!=VFT_APP)return false;
    auto actual=std::to_string(HIWORD(info->dwFileVersionMS))+"."+
        std::to_string(LOWORD(info->dwFileVersionMS))+"."+std::to_string(HIWORD(info->dwFileVersionLS));
    wchar_t* name=nullptr;
    return version==actual && LOWORD(info->dwFileVersionLS)==0 &&
        VerQueryValueW(buf.data(),L"\\StringFileInfo\\040904b0\\ProductName",reinterpret_cast<void**>(&name),&n)
        && n==6 && std::wstring_view(name,n-1)==L"Mochi";
}
bool isX64(const feed::Bytes& bytes){
    IMAGE_DOS_HEADER dos{};
    IMAGE_NT_HEADERS64 nt{};
    if(bytes.size()<sizeof(dos)+sizeof(nt))return false;
    memcpy(&dos,bytes.data(),sizeof(dos));
    if(dos.e_magic!=IMAGE_DOS_SIGNATURE||dos.e_lfanew<static_cast<LONG>(sizeof(dos))||
        size_t(dos.e_lfanew)>bytes.size()-sizeof(nt))return false;
    memcpy(&nt,bytes.data()+dos.e_lfanew,sizeof(nt));
    return nt.Signature==IMAGE_NT_SIGNATURE&&nt.FileHeader.Machine==IMAGE_FILE_MACHINE_AMD64&&
        !(nt.FileHeader.Characteristics&IMAGE_FILE_DLL)&&nt.OptionalHeader.Magic==IMAGE_NT_OPTIONAL_HDR64_MAGIC;
}
struct Stage {
    fs::path path;
    bool owns=false;
    ~Stage(){if(owns)DeleteFileW(path.c_str());}
};
}
bool due(const std::wstring& settings,int64_t now){
    wchar_t text[40]{};
    GetPrivateProfileStringW(L"Mochi",L"lastUpdateCheck",L"0",text,40,settings.c_str());
    auto last=_wtoi64(text);
    return last<=0 || now<last || now-last>=day;
}
void recordCheck(const std::wstring& settings,int64_t now){
    std::error_code error;
    fs::create_directories(fs::path(settings).parent_path(),error);
    if(!error)WritePrivateProfileStringW(L"Mochi",L"lastUpdateCheck",std::to_wstring(now).c_str(),settings.c_str());
}

Install install(const feed::Release& release,const feed::Bytes& bytes) try {
    if(bytes.size()>64*1024*1024||!isX64(bytes)||!feed::matches(bytes,release.sha256))return Install::Invalid;
    std::wstring exe(32768,0);
    auto length=GetModuleFileNameW(nullptr,exe.data(),static_cast<DWORD>(exe.size()));
    if(!length||length>=exe.size())return Install::Failed;
    exe.resize(length);
    if(GetFileAttributesW(exe.c_str())&FILE_ATTRIBUTE_REPARSE_POINT)return Install::Unwritable;
    const std::wstring tag=L"."+std::to_wstring(GetCurrentProcessId())+L"."+std::to_wstring(GetTickCount64());
    Stage staged{exe+tag+L".new"};
    const auto backup=exe+tag+L".bak";
    const auto cwd=fs::path(exe).parent_path();
    auto command=L"\""+exe+L"\" --updated";
    {
        File file(CreateFileW(staged.path.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,nullptr));
        if(file.h==INVALID_HANDLE_VALUE)return Install::Unwritable;
        staged.owns=true;
        DWORD written=0;
        if(!WriteFile(file.h,bytes.data(),static_cast<DWORD>(bytes.size()),&written,nullptr) ||
            written!=bytes.size()||!FlushFileBuffers(file.h))return Install::Unwritable;
    }
    // Re-read the staged file without sharing write access. Check the on-disk
    // image before moving the existing application, including its PE metadata.
    File locked(CreateFileW(staged.path.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,nullptr,
                            OPEN_EXISTING,FILE_FLAG_OPEN_REPARSE_POINT,nullptr));
    if(locked.h==INVALID_HANDLE_VALUE)return Install::Unwritable;
    LARGE_INTEGER size{};
    if(!GetFileSizeEx(locked.h,&size)||size.QuadPart!=static_cast<LONGLONG>(bytes.size()))return Install::Invalid;
    std::array<unsigned char,32768> buffer{};
    for(size_t pos=0;pos<bytes.size();){
        auto want=static_cast<DWORD>(std::min(buffer.size(),bytes.size()-pos));
        DWORD n=0;
        if(!ReadFile(locked.h,buffer.data(),want,&n,nullptr)||n!=want||
            memcmp(buffer.data(),bytes.data()+pos,n)!=0)return Install::Invalid;
        pos+=n;
    }
    if(!versionMatches(staged.path,release.version))return Install::Invalid;
    // NTFS allows renaming a running image within its own directory. Never
    // overwrite an existing backup. Keep that backup if the launch succeeds.
    if(!MoveFileExW(exe.c_str(),backup.c_str(),MOVEFILE_WRITE_THROUGH))return Install::Unwritable;
    if(MoveFileExW(staged.path.c_str(),exe.c_str(),MOVEFILE_WRITE_THROUGH)){
        staged.owns=false;
        STARTUPINFOW si{};si.cb=sizeof(si);
        PROCESS_INFORMATION pi{};
        if(CreateProcessW(exe.c_str(),command.data(),nullptr,nullptr,FALSE,0,nullptr,cwd.c_str(),&si,&pi)){
            CloseHandle(pi.hThread);CloseHandle(pi.hProcess);
            return Install::Started;
        }
        locked.close();
        if(!MoveFileExW(exe.c_str(),staged.path.c_str(),MOVEFILE_WRITE_THROUGH))return Install::RestoreFailed;
        staged.owns=true;
    }
    return MoveFileExW(backup.c_str(),exe.c_str(),MOVEFILE_WRITE_THROUGH)?Install::Failed:Install::RestoreFailed;
}catch(...){return Install::Failed;}
}
