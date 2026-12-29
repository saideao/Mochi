#include "art.h"
#include <objidl.h>
#include <gdiplus.h>
#include <algorithm>
#include <iostream>
#include <set>

namespace {
// Compare the actual alpha masks that Explorer receives, after scaling/tinting.
std::vector<unsigned char> alpha(HICON icon,int n) {
    ICONINFO info{};
    if(!icon||!GetIconInfo(icon,&info))return {};
    BITMAP bitmap{};
    std::vector<unsigned char> result;
    if(GetObjectW(info.hbmColor,sizeof(bitmap),&bitmap)&&bitmap.bmWidth==n&&bitmap.bmHeight==n){
        BITMAPINFO dib{};
        dib.bmiHeader.biSize=sizeof(BITMAPINFOHEADER);
        dib.bmiHeader.biWidth=n;
        dib.bmiHeader.biHeight=-n;
        dib.bmiHeader.biPlanes=1;
        dib.bmiHeader.biBitCount=32;
        std::vector<DWORD> pixels(n*n);
        auto dc=CreateCompatibleDC(nullptr);
        if(GetDIBits(dc,info.hbmColor,0,n,pixels.data(),&dib,DIB_RGB_COLORS)==n)
            for(auto p:pixels) result.push_back(static_cast<unsigned char>(p>>24));
        DeleteDC(dc);
    }
    DeleteObject(info.hbmColor);
    DeleteObject(info.hbmMask);
    return result;
}
bool check() {
    for(int n: {16,20,22,24,28,32,40,48,64}){
        std::set<std::vector<unsigned char>> masks;
        for(int i=0;i<6;++i){
            auto icon=mochi::trayIcon(mochi::Status(i),n);
            auto a=alpha(icon.get(),n);
            if(a.empty() || *std::max_element(a.begin(),a.end())<100 ||
               *std::min_element(a.begin(),a.end())>10 || !masks.insert(a).second){
                std::cerr<<"Bad or duplicate face at "<<n<<"px for state "<<i<<"\n";
                return false;
            }
        }
    }
    return true;
}
}
int main(){
    ULONG_PTR token{};
    Gdiplus::GdiplusStartupInput input;
    if(Gdiplus::GdiplusStartup(&token,&input,nullptr)!=Gdiplus::Ok)return 1;
    bool pass=check();
    Gdiplus::GdiplusShutdown(token);
    return pass?0:1;
}
