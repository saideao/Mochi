#include "art.h"
#include <objidl.h>
#include <gdiplus.h>
#include <shlwapi.h>
#include <algorithm>

namespace mochi {
namespace {
bool light(const wchar_t* name) {
    DWORD value=1,size=sizeof(value);
    RegGetValueW(HKEY_CURRENT_USER,L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        name,RRF_RT_REG_DWORD,nullptr,&value,&size);
    return value!=0;
}
bool highContrast() {
    HIGHCONTRASTW c{};c.cbSize=sizeof(c);
    return SystemParametersInfoW(SPI_GETHIGHCONTRAST,sizeof(c),&c,0) && (c.dwFlags&HCF_HIGHCONTRASTON);
}
Gdiplus::Color rgb(COLORREF c) {return {GetRValue(c),GetGValue(c),GetBValue(c)};}
void round(HDC dc,RECT r,int radius,COLORREF c) {
    auto brush=CreateSolidBrush(c);
    auto old=SelectObject(dc,brush);
    auto pen=SelectObject(dc,GetStockObject(NULL_PEN));
    RoundRect(dc,r.left,r.top,r.right+1,r.bottom+1,2*radius,2*radius);
    SelectObject(dc,pen);SelectObject(dc,old);DeleteObject(brush);
}
void dot(HDC dc,int x,int y,int d,COLORREF bg,COLORREF fg,bool hollow){
    Gdiplus::Graphics g(dc);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    Gdiplus::SolidBrush base(rgb(bg)),mark(rgb(fg));
    const int b=std::max(1,d/6);
    g.FillEllipse(&base,x-b,y-b,d+2*b,d+2*b);
    g.FillEllipse(&mark,x,y,d,d);
    if(hollow){
        int m=std::max(1,d/4);
        g.FillEllipse(&base,x+m,y+m,d-2*m,d-2*m);
    }
}
}
void Skin::read() {
    contrast=highContrast();dark=!light(L"AppsUseLightTheme");
    bg=dark?RGB(39,40,45):RGB(249,250,252);
    footer=dark?RGB(33,34,38):RGB(241,243,247);
    ink=dark?RGB(248,248,249):RGB(27,28,32);
    sub=dark?RGB(190,193,201):RGB(86,90,99);
    edge=dark?RGB(65,67,74):RGB(223,225,229);
    hover=dark?RGB(56,58,65):RGB(232,235,241);
    highlight=dark?RGB(125,203,255):RGB(0,98,184);
    if(contrast) {
        bg=footer=GetSysColor(COLOR_WINDOW);ink=sub=edge=GetSysColor(COLOR_WINDOWTEXT);
        hover=highlight=GetSysColor(COLOR_HIGHLIGHT);
    }
}
COLORREF Skin::color(Status s,bool text)const {
    if(contrast)return ink;
    switch(s){
    case Status::Approval: return text?(dark?RGB(255,214,117):RGB(131,86,0)):RGB(246,187,13);
    case Status::Maybe:
    case Status::Question: return text?(dark?RGB(255,169,94):RGB(166,68,5)):RGB(241,131,28);
    case Status::Done: return text?(dark?RGB(107,222,139):RGB(6,117,51)):RGB(44,193,91);
    case Status::Working:return text?highlight:RGB(34,147,239);
    default:return sub;
    }
}
void fill(HDC dc,RECT rect,COLORREF color){
    auto b=CreateSolidBrush(color);FillRect(dc,&rect,b);DeleteObject(b);
}
// Preserve the full canvas, including the question mark and paws. Windows
// supplies a square notification slot, whereas the source is 22 by 18.
Icon trayIcon(Status s,int n) {
    HINSTANCE module=GetModuleHandleW(nullptr);
    auto id=MAKEINTRESOURCEW((n==22?100:200)+static_cast<int>(s));
    auto res=FindResourceW(module,id,RT_RCDATA);
    if(!res)return {};
    auto stream=SHCreateMemStream(static_cast<const BYTE*>(LockResource(LoadResource(module,res))),SizeofResource(module,res));
    if(!stream)return {};
    HICON icon=nullptr;
    {
        Gdiplus::Bitmap image(stream);
        Gdiplus::Bitmap out(n,n,PixelFormat32bppARGB);
        int h=MulDiv(n,18,22);
        {
            Gdiplus::Graphics g(&out);
            g.Clear(Gdiplus::Color(0,0,0,0));
            g.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
            g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);
            g.DrawImage(&image,0,(n-h)/2,n,h);
        }
        auto tint=highContrast()?GetSysColor(COLOR_WINDOWTEXT):light(L"SystemUsesLightTheme")?RGB(16,16,18):RGB(255,255,255);
        for(int y=0;y<n;++y)for(int x=0;x<n;++x){
            Gdiplus::Color p;out.GetPixel(x,y,&p);
            out.SetPixel(x,y,Gdiplus::Color(p.GetA(),GetRValue(tint),GetGValue(tint),GetBValue(tint)));
        }
        out.GetHICON(&icon);
    }
    stream->Release();
    return Icon(icon,DestroyIcon);
}
void Art::paint(HDC dest,RECT r,Part part,bool hot,bool focus,const std::wstring& caption,
                const Row* row,int number,const std::wstring& extra) const {
    const int w=r.right-r.left,h=r.bottom-r.top;
    if(w<=0||h<=0)return;
    auto dc=CreateCompatibleDC(dest);
    auto bm=CreateCompatibleBitmap(dest,w,h);
    auto original=SelectObject(dc,bm);
    RECT area{0,0,w,h};
    const bool footer=part==Part::Windows||part==Part::Quit||part==Part::Back;
    auto bg=footer?skin.footer:skin.bg;
    fill(dc,area,bg);
    if(hot||focus){bg=skin.hover;round(dc,area,px(6),bg);}
    auto ink=skin.contrast&&(hot||focus)?GetSysColor(COLOR_HIGHLIGHTTEXT):skin.ink;
    auto sub=skin.contrast?ink:skin.sub;
    SetBkMode(dc,TRANSPARENT);
    auto text=[&](const std::wstring& t, int x, int to, int y, int size, COLORREF c,
                  int weight=400,UINT align=DT_LEFT,bool symbol=false){
        if(t.empty()||to<=x)return;
        auto font=CreateFontW(-px(size),0,0,0,weight,FALSE,FALSE,FALSE,DEFAULT_CHARSET,OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,CLEARTYPE_QUALITY,DEFAULT_PITCH,
            symbol?L"Segoe MDL2 Assets":zh?L"Microsoft YaHei UI":L"Segoe UI");
        auto prev=SelectObject(dc,font);
        SetTextColor(dc,c);
        RECT box{x,y-px(15),to,y+px(15)};
        DrawTextW(dc,t.c_str(),-1,&box,DT_NOPREFIX|DT_END_ELLIPSIS|DT_VCENTER|DT_SINGLELINE|align);
        SelectObject(dc,prev);DeleteObject(font);
        return;
    };
    if(part==Part::Heading){
        text(caption,px(17),px(94),h/2,17,ink,600);
        text(extra,px(94),w-px(5),h/2+px(1),12,sub,400,DT_RIGHT);
    }else if(part==Part::Entry && row){
        auto& s=row->session;
        int size=px(26),x=px(11),y=(h-size)/2;
        if(row->icon) {
            const auto agent=s.agent==Agent::Unknown && !row->choices.empty()?
                row->choices.front().agent:s.agent;
            bool plate=agent==Agent::Codex||agent==Agent::Antigravity;
            if(plate) round(dc,{x,y,x+size,y+size},px(7),RGB(255,255,255));
            int pad=agent==Agent::Codex?px(1):agent==Agent::Antigravity?px(3):0;
            DrawIconEx(dc,x+pad,y+pad,row->icon.get(),size-2*pad,size-2*pad,0,nullptr,DI_NORMAL);
        }
        if(!row->gone&&s.status!=Status::Idle){
            dot(dc,x+size-px(7),y+size-px(7),px(9),bg,skin.color(s.status,false),s.status==Status::Maybe);
        }
        const bool target=s.agent==Agent::Unknown;
        const int left=px(49),right=w-px(33);
        const int end=target?right:right-px(zh?77:106);
        text(caption,left,end,h/2-px(10),14,row->gone?sub:ink,600);
        text(extra,left,right,h/2+px(10),12,sub);
        if(!target)text(rowStatus(*row,zh),end,right,h/2-px(9),12,
            row->gone?sub:skin.contrast?ink:skin.color(s.status,true),400,DT_RIGHT);
        if(number>0&&number<=9)text(std::to_wstring(number),right+px(7),w-px(7),h/2,12,sub,400,DT_CENTER);
    }else if(part==Part::Empty){
        text(caption,px(6),w-px(6),h/2,13,sub,400,DT_CENTER);
    }else if(part==Part::Settings ||part==Part::Prev||part==Part::Next){
        text(part==Part::Settings?L"\ue713":part==Part::Prev?L"\ue70e":L"\ue70d",0,w,h/2,
            part==Part::Settings?17:12,ink,400,DT_CENTER,true);
    }else {
        text(part==Part::Windows?L"\ue8a7":part==Part::Back?L"\ue72b":L"\ue7e8",
             px(9),px(29),h/2,16,ink,400,DT_CENTER,true);
        text(caption,px(36),w-px(4),h/2,13,ink);
    }
    if(focus) {
        RECT line{px(2),h/4,px(5),3*h/4};fill(dc,line,skin.contrast?ink:skin.highlight);
    }
    BitBlt(dest,r.left,r.top,w,h,dc,0,0,SRCCOPY);
    SelectObject(dc,original);DeleteObject(bm);DeleteDC(dc);
}
}
