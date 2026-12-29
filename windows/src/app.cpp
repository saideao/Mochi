#include "app.h"
#include "art.h"
#include "monitor.h"
#include "observer.h"
#include "targets.h"
#include "language.h"
#include "update.h"
#include <objidl.h>
#include <gdiplus.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <imm.h>
#include <shellapi.h>
#include <shellscalingapi.h>
#include <windowsx.h>
#include <algorithm>
#include <future>
#include <map>
#include <utility>

namespace mochi {
namespace {
constexpr UINT trayMessage=WM_APP+10, reopenMessage=WM_APP+11;
constexpr UINT_PTR retryTimer=9, scheduleTimer=10, updateTimer=11;
constexpr int gearId=11, listId=12, quitId=13, backId=14, upId=15, downId=16, firstEntry=100;
constexpr int showId=20, shortcutId=22, refreshId=23, checkId=24, automaticId=25, languageId=26;
constexpr int filterId=30, hookId=40;
constexpr wchar_t appClass[]=L"Mochi.Windows.Tray.1";
constexpr wchar_t previewClass[]=L"Mochi.Windows.Preview.1";
const UINT taskbarMessage=RegisterWindowMessageW(L"TaskbarCreated");

struct GUI {
    Paths paths;
    bool preview,zh=false;
    Language language=Language::System;
    bool automatic=true,manualCheck=false;
    std::optional<feed::Release> available;
    std::future<std::optional<feed::Release>> checking;
    std::future<feed::Bytes> downloading;
    Art art;
    std::wstring settings;
    HWND window{};
    HINSTANCE instance=GetModuleHandleW(nullptr);
    std::unique_ptr<Monitor> monitor;
    Snapshot snapshot;
    std::vector<Row> live,rows,picker;
    std::vector<HWND> buttons;
    std::map<int,HWND> controls;
    std::array<bool,3> enabled{true,true,true};
    bool loaded=false, captured=false, registered=false, picking=false, hotkey=false, quitting=false;
    int offset=0,selected=-1,perPage=6,hover=-1;
    int panelHeight=0;
    RECT work{},anchor{};
    Summary summary;
    Icon face;
    Status current=Status::Idle;
    std::wstring currentTip;
    NOTIFYICONDATAW note{};

    GUI(Paths p,bool sample,std::optional<bool> forced):paths(std::move(p)),preview(sample) {
        settings=(paths.data/L"settings.ini").wstring();
        if(!preview){
            for(int i=0;i<3;++i)enabled[i]=get(L"show"+std::to_wstring(i),1)!=0;
            language=loadLanguage(settings);
            automatic=get(L"automaticUpdates",1)!=0;
        }
        if(forced)language=*forced?Language::Chinese:Language::English;
        art.zh=zh=useChinese(language);
    }
    int get(const std::wstring& key,int value)const {
        return GetPrivateProfileIntW(L"Mochi",key.c_str(),value,settings.c_str());
    }
    void save(const std::wstring& key,bool value) {
        if(preview)return;
        std::error_code ec;
        std::filesystem::create_directories(paths.data,ec);
        if(ec||!WritePrivateProfileStringW(L"Mochi",key.c_str(),value?L"1":L"0",settings.c_str()))
            alert(tr(L"无法保存设置。",L"Could not save preferences."));
    }
    const wchar_t* tr(const wchar_t* cn,const wchar_t* en) const {return zh?cn:en;}
    void alert(const std::wstring& text,UINT type=MB_ICONWARNING) {
        bool prev=std::exchange(captured,true);
        MessageBoxW(window,text.c_str(),L"Mochi",type|MB_OK);
        captured=prev;
    }
    int px(int v)const{return art.px(v);}
    const std::vector<Row>& shown() const {return picking?picker:rows;}
    std::wstring title(const Row& row) const {
        if(row.session.agent==Agent::Unknown)return row.choices.empty()?L"":row.choices[0].name;
        return agentName(row.session.agent,row.session.origin==Origin::Desktop);
    }
    std::wstring detail(const Row& row)const {
        if(row.session.agent==Agent::Unknown)return row.choices.empty()?L"":row.choices[0].title;
        return subtitle(row,zh);
    }
    void theme(){
        art.skin.read();
        BOOL dark=art.skin.dark;
        DwmSetWindowAttribute(window,DWMWA_USE_IMMERSIVE_DARK_MODE,&dark,sizeof(dark));
        DWM_WINDOW_CORNER_PREFERENCE corner=DWMWCP_ROUND;
        DwmSetWindowAttribute(window,DWMWA_WINDOW_CORNER_PREFERENCE,&corner,sizeof(corner));
        if(registered)tray(true);
        RedrawWindow(window,nullptr,nullptr,RDW_INVALIDATE|RDW_ALLCHILDREN);
    }
    void tray(bool force=false){
        auto tip=std::wstring(preview?tr(L"Mochi · 预览",L"Mochi · Preview"):L"Mochi")+L"  ·  "+summary.text(zh);
        for(auto& r:live){
            auto part=L"\n"+title(r)+L"  "+rowStatus(r,zh);
            if(tip.size()+part.size()>=std::size(note.szTip))break;
            tip+=part;
        }
        if(registered&&!force&&summary.top==current&&tip==currentTip)return;
        if(force||!face||summary.top!=current){
            int n=GetSystemMetricsForDpi(SM_CXSMICON,GetDpiForSystem());
            face=trayIcon(summary.top,std::clamp(n,16,64));
        }
        current=summary.top; currentTip=tip;
        note.cbSize=sizeof(note);note.uID=1;note.hWnd=window;
        note.uCallbackMessage=trayMessage;
        note.uFlags=NIF_MESSAGE|NIF_ICON|NIF_TIP|NIF_SHOWTIP;
        note.hIcon=face?face.get():LoadIconW(instance,MAKEINTRESOURCEW(1));
        wcsncpy_s(note.szTip,tip.c_str(),_TRUNCATE);
        if(!Shell_NotifyIconW(registered?NIM_MODIFY:NIM_ADD,&note)){
            registered=false;
            SetTimer(window,retryTimer,3000,nullptr);
            return;
        }
        if(!registered){
            registered=true;note.uVersion=NOTIFYICON_VERSION_4;
            Shell_NotifyIconW(NIM_SETVERSION,&note);
        }
        KillTimer(window,retryTimer);
    }
    void rebuild(bool reset=false){
        summary={};live.clear();
        for(const auto& r:snapshot.rows){
            auto i=static_cast<size_t>(r.session.agent);
            if(i>=enabled.size()||!enabled[i])continue;
            live.push_back(r);
            summary.add(r.session.status);
        }
        tray();
        if(IsWindowVisible(window)){
            auto prior=rows.size();
            rows=reset?live:updateInPlace(std::move(rows),live);
            if(reset){offset=0;selected=-1;picking=false;}
            if(!picking) layout(reset||prior!=rows.size());
        }
    }
    void position(){
        NOTIFYICONIDENTIFIER identifier{};
        identifier.cbSize=sizeof(identifier);identifier.hWnd=window;identifier.uID=1;
        if(FAILED(Shell_NotifyIconGetRect(&identifier,&anchor))||IsRectEmpty(&anchor)){
            POINT p{};GetCursorPos(&p);anchor={p.x,p.y,p.x+1,p.y+1};
        }
        auto monitorHandle=MonitorFromRect(&anchor,MONITOR_DEFAULTTONEAREST);
        MONITORINFO info{};info.cbSize=sizeof(info);GetMonitorInfoW(monitorHandle,&info);
        work=info.rcWork;
        UINT dx=96,dy=96;
        if(FAILED(GetDpiForMonitor(monitorHandle,MDT_EFFECTIVE_DPI,&dx,&dy)))dx=GetDpiForSystem();
        art.dpi=dx;
        perPage=std::clamp((int(work.bottom-work.top)-px(175))/px(56),1,9);
    }
    HWND makeButton(int id){
        auto b=CreateWindowExW(0,WC_BUTTONW,L"",WS_CHILD|WS_VISIBLE|BS_OWNERDRAW|WS_TABSTOP,
            0,0,1,1,window,reinterpret_cast<HMENU>(INT_PTR(id)),instance,nullptr);
        controls[id]=b;return b;
    }
    void init(){
        theme();
        for(int i=gearId;i<=downId;++i)makeButton(i);
        for(int i=0;i<9;++i)buttons.push_back(makeButton(firstEntry+i));
        // This menu has no text fields. Keep A and Q as menu shortcuts with an IME active.
        ImmAssociateContextEx(window,nullptr,IACE_CHILDREN);
        if(!preview&&get(L"hotkey",0)) hotkey=RegisterHotKey(window,1,MOD_ALT|MOD_SHIFT|MOD_NOREPEAT,'M')!=FALSE;
        tray();
        monitor=std::make_unique<Monitor>(window,paths,preview);
        if(update::configured&&!preview&&automatic)SetTimer(window,scheduleTimer,5000,nullptr);
    }
    bool paging()const{return int(shown().size())>perPage;}
    int visibleCount()const {return std::min(perPage,int(shown().size())-offset);}
    void layout(bool reposition){
        auto& v=shown();
        offset=std::clamp(offset,0,std::max(0,int(v.size())-perPage));
        int count=visibleCount();
        int h=52+56*std::max(1,count)+6+(paging()?30:0)+49;
        int width=std::min(px(365),int(work.right-work.left)-px(10));
        int height=px(h);
        if(reposition||height!=panelHeight){
            panelHeight=height;
            int left=std::clamp(int(anchor.left+anchor.right)/2-width/2,
                int(work.left)+px(5),int(work.right)-width-px(5));
            int top=anchor.top-height-px(7);
            if(top<work.top)top=anchor.bottom+px(7);
            top=std::clamp(top,int(work.top)+px(4),std::max(int(work.top)+px(4),int(work.bottom)-height-px(4)));
            SetWindowPos(window,HWND_TOPMOST,left,top,width,height,SWP_NOACTIVATE|SWP_NOOWNERZORDER);
        }
        auto place=[&](int id,int x,int y,int w,int bh,bool visible,const std::wstring& name){
            auto b=controls.at(id);
            if(!visible){ShowWindow(b,SW_HIDE);return;}
            if(reposition)SetWindowPos(b,nullptr,x,y,w,bh,SWP_NOZORDER|SWP_NOACTIVATE|SWP_SHOWWINDOW);
            SetWindowTextW(b,name.c_str());
            InvalidateRect(b,nullptr,FALSE);
        };
        place(gearId,width-px(44),px(7),px(36),px(36),true,tr(L"设置",L"Settings"));
        place(listId,px(7),height-px(43),px(170),px(37),!picking,tr(L"选择窗口",L"Choose window"));
        place(backId,px(7),height-px(43),px(105),px(37),picking,tr(L"返回",L"Back"));
        place(quitId,width-px(90),height-px(43),px(83),px(37),true,tr(L"退出",L"Quit"));
        place(upId,px(7),height-px(78),px(48),px(26),paging(),tr(L"上一页",L"Previous page"));
        place(downId,width-px(55),height-px(78),px(48),px(26),paging(),tr(L"下一页",L"Next page"));
        for(int i=0;i<9;++i){
            if(i>=count){ShowWindow(buttons[i],SW_HIDE);continue;}
            const Row& r=v[offset+i];
            auto name=title(r)+L" "+detail(r)+(picking?L"":L" "+rowStatus(r,zh));
            place(firstEntry+i,px(7),px(52+56*i),width-px(14),px(54),true,name);
            EnableWindow(buttons[i],!r.gone);
        }
        InvalidateRect(window,nullptr,FALSE);
    }
    void show(){
        if(captured)return;
        position();
        picking=false;rows=live;
        offset=0;selected=hover=-1;
        layout(true);
        ShowWindow(window,SW_SHOW);
        SetForegroundWindow(window);
        SetFocus(window);
        monitor->request();
    }
    void hide(){
        ShowWindow(window,SW_HIDE);
        rows.clear();picker.clear();picking=false;selected=hover=-1;
    }
    void toggle(){if(IsWindowVisible(window))hide();else show();}
    void page(int delta) {
        int n=std::clamp(offset+delta,0,std::max(0,int(shown().size())-perPage));
        if(n!=offset){offset=n;selected=-1;layout(true);}
    }
    void back(){
        if(!picking){if(preview)DestroyWindow(window);else hide();return;}
        picking=false;offset=0;selected=-1;picker.clear();layout(true);
    }
    void chooseWindows(const std::vector<Target>& choices){
        picker.clear();
        for(auto& t:choices){
            if(!preview){
                auto fromAgent=t.agent!=Agent::Unknown && enabled[static_cast<int>(t.agent)];
                bool used=std::any_of(live.begin(),live.end(),[&](auto& r){
                    return std::any_of(r.choices.begin(),r.choices.end(),[&](auto& c){return c.hwnd==t.hwnd;});
                });
                if(!fromAgent&&!used)continue;
            }
            Row r;r.key=std::to_wstring(reinterpret_cast<UINT_PTR>(t.hwnd));
            r.choices={t};r.icon=loadIcon(t,48);
            picker.push_back(std::move(r));
        }
        picking=true;offset=0;selected=-1;layout(true);
        SetFocus(window);
    }
    void choose(int index){
        if(index<0||index>=int(shown().size()))return;
        auto row=shown()[index];
        if(row.gone)return;
        if(preview){alert(tr(L"预览模式不会切换真实窗口。",L"Preview mode leaves real windows untouched."),MB_ICONINFORMATION);return;}
        if(!picking&&row.session.agent==Agent::Codex&&row.session.origin==Origin::Desktop&&
           !row.openOnly&&!row.choices.empty()){
            captured=true;
            auto accepted=openCodexThread(row.session.id);
            captured=false;
            if(accepted){monitor->request(false,row.key,row.session.since);hide();return;}
        }
        if(row.choices.size()>1 || (!picking && row.choices.size()==1 &&
                !directMatch(row.session,row.choices.front()))){
            chooseWindows(row.choices);return;
        }
        if(row.choices.empty()){
            monitor->request();
            alert(tr(L"暂时无法确定窗口。请在原应用中查看此会话。",L"No matching window yet. Check the session in its original app."),MB_ICONINFORMATION);
            return;
        }
        captured=true;
        bool switched=activateTarget(row.choices[0]);
        captured=false;
        if(switched)monitor->request(false,row.key,row.session.since);
        else monitor->request();
        hide();
    }
    void command(int id){
        if(id>=firstEntry&&id<firstEntry+visibleCount())choose(offset+id-firstEntry);
        else if(id==listId)chooseWindows(snapshot.windows);
        else if(id==backId)back();
        else if(id==quitId)DestroyWindow(window);
        else if(id==upId)page(-perPage);
        else if(id==downId)page(perPage);
        else if(id==gearId){RECT r{};GetWindowRect(controls[gearId],&r);menu({r.right,r.bottom});}
    }
    void menu(POINT at);
    void checkUpdates(bool manual);
    void offerUpdate();
    void finishUpdate();
    void setLanguage(Language value,bool persist){
        language=value;
        art.zh=zh=useChinese(value);
        if(persist&&!preview&&!saveLanguage(settings,value))
            alert(tr(L"无法保存语言设置。",L"Could not save your language preference."));
        rebuild(true);
    }
    void paint();
    void draw(const DRAWITEMSTRUCT& d);
    bool key(WPARAM key);
    LRESULT message(UINT msg,WPARAM w,LPARAM l);
    static LRESULT CALLBACK proc(HWND h,UINT msg,WPARAM w,LPARAM l) {
        auto self=reinterpret_cast<GUI*>(GetWindowLongPtrW(h,GWLP_USERDATA));
        if(msg==WM_NCCREATE){
            self=static_cast<GUI*>(reinterpret_cast<CREATESTRUCTW*>(l)->lpCreateParams);
            self->window=h;
            SetWindowLongPtrW(h,GWLP_USERDATA,reinterpret_cast<LONG_PTR>(self));
        }
        return self?self->message(msg,w,l):DefWindowProcW(h,msg,w,l);
    }
};

void GUI::checkUpdates(bool manual){
    if(checking.valid()||downloading.valid())return;
    if(!update::configured||preview){
        if(manual){
            std::string version=MOCHI_VERSION;
            auto text=L"Mochi "+std::wstring(version.begin(),version.end())+L"\n\n";
            if(!update::configured)text+=tr(L"尚未配置更新源。当前版本不会联网检查更新。",
                L"No update source is configured. This build does not contact an update server.");
            else text+=tr(L"预览模式不会联网检查更新。",L"Preview mode does not check for updates.");
            alert(text,MB_ICONINFORMATION);
        }
        return;
    }
    try{
        manualCheck=manual;
        checking=std::async(std::launch::async,[]{
            return feed::check(MOCHI_UPDATE_FEED,MOCHI_UPDATE_KEY,MOCHI_VERSION);
        });
        SetTimer(window,updateTimer,250,nullptr);
        update::recordCheck(settings,nowMs());
    }catch(...){
        if(manual)alert(tr(L"无法开始检查更新。",L"Could not start the update check."));
    }
}

void GUI::offerUpdate(){
    if(!available||downloading.valid()||checking.valid()||preview)return;
    auto question=L"Mochi "+std::wstring(available->version.begin(),available->version.end())+
        tr(L" 可用。现在下载并重启 Mochi 吗？\n\n现有设置和 Hook 路径会保留。",
           L" is available. Download it and restart Mochi now?\n\nYour settings and hook paths will be preserved.");
    const bool wasCaptured=std::exchange(captured,true);
    auto answer=MessageBoxW(window,question.c_str(),L"Mochi",MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2);
    captured=wasCaptured;
    if(answer!=IDYES)return;
    try{
        downloading=std::async(std::launch::async,[release=*available]{return feed::download(release);});
        SetTimer(window,updateTimer,250,nullptr);
    }catch(...){
        alert(tr(L"无法开始下载。",L"Could not start the download."));
    }
}

void GUI::finishUpdate(){
    constexpr auto poll=std::chrono::milliseconds(0);
    if(checking.valid()){
        if(checking.wait_for(poll)!=std::future_status::ready)return;
        KillTimer(window,updateTimer);
        try{
            auto result=checking.get();
            if(!manualCheck&&!automatic)return;
            available=std::move(result);
            // A scheduled check only changes the next menu, never the face.
            if(!manualCheck)return;
            if(available)offerUpdate();
            else alert(tr(L"你使用的是最新版本。",L"Mochi is up to date."),MB_ICONINFORMATION);
        }catch(...){
            if(manualCheck)alert(tr(L"无法获取或验证更新清单。请稍后重试。",
                                   L"Could not retrieve or verify the update manifest. Try again later."));
        }
    }else if(downloading.valid()){
        if(downloading.wait_for(poll)!=std::future_status::ready)return;
        KillTimer(window,updateTimer);
        auto result=update::Install::Invalid;
        try{
            auto bytes=downloading.get();
            if(available)result=update::install(*available,bytes);
        }catch(...){}
        if(result==update::Install::Started){DestroyWindow(window);return;}
        available.reset();
        if(result==update::Install::Invalid)
            alert(tr(L"下载或验证失败。已保留当前版本。",L"Download or verification failed. Your current version is unchanged."));
        else if(result==update::Install::RestoreFailed)
            alert(tr(L"无法还原程序。请检查程序目录中的 .bak 备份。",
                     L"Could not restore Mochi. Check the .bak backup in the program folder."));
        else alert(tr(L"无法安装更新。请检查程序目录的写入权限，稍后重试。",
                      L"Could not install the update. Check write access to the program folder and try again."));
    }
}

void GUI::menu(POINT at){
    if(captured)return;
    captured=true;
    auto popup=CreatePopupMenu(),agents=CreatePopupMenu(),hooks=CreatePopupMenu(),languages=CreatePopupMenu();
    auto add=[](HMENU m,UINT_PTR id,const wchar_t* name,bool checked=false){
        AppendMenuW(m,MF_STRING|(checked?MF_CHECKED:0),id,name);
    };
    add(popup,showId,tr(L"打开 Mochi",L"Open Mochi"));
    AppendMenuW(popup,MF_SEPARATOR,0,nullptr);
    std::array<bool,3> installed{};
    for(int i=0;i<3;i++){
        add(agents,filterId+i,agentName(Agent(i)),enabled[i]);
        if(!preview)installed[i]=hookEnabled(Agent(i),paths);
        add(hooks,hookId+i,agentName(Agent(i)),installed[i]);
    }
    AppendMenuW(popup,MF_POPUP,reinterpret_cast<UINT_PTR>(agents),tr(L"显示的应用",L"Show agents"));
    AppendMenuW(popup,MF_POPUP|(preview?MF_GRAYED:0),reinterpret_cast<UINT_PTR>(hooks),tr(L"更准的状态 · Hook",L"More accurate status · Hooks"));
    add(popup,shortcutId,tr(L"全局快捷键\tAlt + Shift + M",L"Global shortcut\tAlt + Shift + M"),hotkey);
    add(languages,languageId,tr(L"跟随系统",L"System default"));
    add(languages,languageId+1,L"简体中文");
    add(languages,languageId+2,L"English");
    CheckMenuRadioItem(languages,languageId,languageId+2,languageId+int(language),MF_BYCOMMAND);
    AppendMenuW(popup,MF_POPUP,reinterpret_cast<UINT_PTR>(languages),L"语言 / Language");
    add(popup,refreshId,tr(L"重新扫描",L"Refresh"));
    AppendMenuW(popup,MF_SEPARATOR,0,nullptr);
    if(checking.valid()||downloading.valid()){
        const auto busy=checking.valid()?tr(L"正在检查更新…",L"Checking for updates…"):
            tr(L"正在下载并验证…",L"Downloading and verifying…");
        AppendMenuW(popup,MF_STRING|MF_GRAYED,checkId,busy);
    }else if(available){
        auto label=std::wstring(tr(L"更新至 ",L"Update to "))+std::wstring(available->version.begin(),available->version.end())+L"…";
        add(popup,checkId,label.c_str());
    }else add(popup,checkId,tr(L"检查更新…",L"Check for Updates…"));
    add(popup,automaticId,tr(L"自动检查更新",L"Automatically Check for Updates"),automatic);
    AppendMenuW(popup,MF_SEPARATOR,0,nullptr);
    add(popup,quitId,tr(L"退出 Mochi",L"Quit Mochi"));
    SetForegroundWindow(window);
    auto id=TrackPopupMenuEx(popup,TPM_RIGHTALIGN|TPM_RETURNCMD|TPM_NONOTIFY|TPM_RIGHTBUTTON,
        at.x,at.y,window,nullptr);
    DestroyMenu(popup);
    PostMessageW(window,WM_NULL,0,0);
    const bool languageChange=id>=languageId&&id<languageId+3;
    if(languageChange){
        setLanguage(Language(id-languageId),true);
    }else if(id==checkId){
        if(available)offerUpdate();
        else checkUpdates(true);
    }else if(id==automaticId){
        automatic=!automatic;
        save(L"automaticUpdates",automatic);
        if(automatic&&update::configured&&!preview)SetTimer(window,scheduleTimer,5000,nullptr);
        else KillTimer(window,scheduleTimer);
        if(!automatic&&!downloading.valid())available.reset();
    }else if(id==shortcutId){
        if(hotkey){UnregisterHotKey(window,1);hotkey=false;}
        else if(RegisterHotKey(window,1,MOD_ALT|MOD_SHIFT|MOD_NOREPEAT,'M'))hotkey=true;
        else alert(tr(L"该快捷键已被占用。",L"The shortcut is already in use."));
        save(L"hotkey",hotkey);
    }else if(id>=filterId&&id<filterId+3){
        auto i=id-filterId;enabled[i]=!enabled[i];
        save(L"show"+std::to_wstring(i),enabled[i]);rebuild(true);
    }else if(!preview && id>=hookId&&id<hookId+3){
        int i=id-hookId;
        bool enable=!installed[i];
        auto file=i==0?paths.codex/L"hooks.json":i==1?paths.claude/L"settings.json":paths.gemini/L"config/hooks.json";
        std::wstring question=agentName(Agent(i));
        question+=enable?tr(L" · 开启 Hook？",L" · Enable hooks?"):tr(L" · 关闭 Hook？",L" · Disable hooks?");
        question+=L"\n\n"+file.wstring()+L"\n\n";
        question+=tr(L"Mochi 会备份已有配置，保留其他 Hook。只记录本机状态，不会自动批准操作。",
                     L"Mochi backs up existing settings and preserves other hooks. It records local status and never approves actions.");
        if(MessageBoxW(window,question.c_str(),L"Mochi",MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2)==IDYES){
            std::wstring error;
            if(!configureHook(Agent(i),paths,enable,error)){
                if(zh)alert(L"无法更新 Hook。请检查配置格式、文件权限和程序路径。\n\n"+file.wstring());
                else alert(L"Could not update hooks.\n\n"+error);
            }else{
                if(enable)alert(i==0?tr(L"已写入配置。请在 Codex 设置或 /hooks 中核对并信任新命令，再新建会话。",L"Configuration saved. Review and trust the new commands in Codex settings or /hooks, then start a new chat."):
                    tr(L"已写入配置。请重开应用并新建会话，确认能收到回调。",L"Configuration saved. Reopen the app and start a new chat to check for events."),MB_ICONINFORMATION);
                monitor->request(true);
            }
        }
    }else if(id==refreshId)monitor->request(true);
    captured=false;
    if(id==quitId){DestroyWindow(window);return;}
    if(id==showId||languageChange||id==refreshId)show();
    else if(IsWindowVisible(window)&&GetForegroundWindow()!=window)hide();
}

void GUI::paint(){
    PAINTSTRUCT ps{};
    auto dc=BeginPaint(window,&ps);
    RECT area{};GetClientRect(window,&area);
    int w=area.right,h=area.bottom;
    fill(dc,area,art.skin.bg);
    fill(dc,{0,h-px(49),w,h},art.skin.footer);
    fill(dc,{0,h-px(49),w,h-px(49)+1},art.skin.edge);
    auto heading=picking?tr(L"窗口",L"Windows"):L"Mochi";
    auto info=picking?std::to_wstring(picker.size()):summary.text(zh);
    if(preview)info=tr(L"预览  ·  ",L"Preview  ·  ")+info;
    art.paint(dc,{0,0,w-px(50),px(49)},Part::Heading,false,false,heading,nullptr,0,info);
    if(shown().empty()){
        auto status=picking?tr(L"没有可切换的窗口",L"No matching windows"):
            !loaded?tr(L"正在读取本机状态…",L"Reading local activity…"):
            snapshot.error?tr(L"暂时无法读取状态",L"Activity unavailable"):
            tr(L"暂未发现打开的 Agent",L"No agents open");
        art.paint(dc,{0,px(52),w,px(105)},Part::Empty,false,false,status);
    }
    if(paging()){
        auto range=std::to_wstring(offset+1)+L" – "+std::to_wstring(offset+visibleCount())+L"  /  "+std::to_wstring(shown().size());
        art.paint(dc,{px(58),h-px(78),w-px(58),h-px(52)},Part::Empty,false,false,range);
    }
    EndPaint(window,&ps);
}
void GUI::draw(const DRAWITEMSTRUCT& d){
    int id=int(d.CtlID);
    int index=id-firstEntry;
    bool focused=(id>=firstEntry&&selected==index)||(d.itemState&ODS_FOCUS);
    bool hot=id==hover||(d.itemState&ODS_SELECTED);
    if(id>=firstEntry){
        if(index>=visibleCount())return;
        const auto& row=shown()[offset+index];
        art.paint(d.hDC,d.rcItem,Part::Entry,hot&&!row.gone,focused,title(row),&row,index+1,detail(row));
    }else{
        Part part=id==gearId?Part::Settings:id==listId?Part::Windows:id==quitId?Part::Quit:
            id==backId?Part::Back:id==upId?Part::Prev:Part::Next;
        wchar_t caption[100]{};GetWindowTextW(d.hwndItem,caption,100);
        art.paint(d.hDC,d.rcItem,part,hot,focused,caption);
    }
}
bool GUI::key(WPARAM key){
    if(captured||!IsWindowVisible(window))return false;
    int count=visibleCount();
    if(key>='1'&&key<='9'){if(int(key-'0')<=count)choose(offset+int(key-'1'));return true;}
    if(key>=VK_NUMPAD1&&key<=VK_NUMPAD9)return this->key('1'+key-VK_NUMPAD1);
    switch(key){
    case VK_ESCAPE:back();break;
    case VK_UP:case VK_DOWN:
        if(count>0){
            int where=selected<0?(key==VK_DOWN?0:count-1):selected+(key==VK_DOWN?1:-1);
            if(where>=count&&offset+count<int(shown().size())){page(1);where=count-1;}
            else if(where<0&&offset>0){page(-1);where=0;}
            selected=(where+count)%count;
            if(controls.contains(hover))InvalidateRect(controls.at(hover),nullptr,FALSE);
            hover=-1;
            SetFocus(window);for(auto b:buttons)InvalidateRect(b,nullptr,FALSE);
        }
        break;
    case VK_RETURN:
        if(GetFocus()!=window)command(GetDlgCtrlID(GetFocus()));
        else if(count>0)choose(offset+std::max(selected,0));
        break;
    case VK_TAB:{
        auto next=GetNextDlgTabItem(window,GetFocus()==window?nullptr:GetFocus(),(GetKeyState(VK_SHIFT)&0x8000)!=0);
        if(next){selected=-1;SetFocus(next);RedrawWindow(window,nullptr,nullptr,RDW_INVALIDATE|RDW_ALLCHILDREN);}
        break;
    }
    case VK_PRIOR:page(-perPage);break;
    case VK_NEXT:page(perPage);break;
    case 'A':chooseWindows(snapshot.windows);break;
    case 'Q':DestroyWindow(window);break;
    default:return false;
    }
    return true;
}
LRESULT GUI::message(UINT msg,WPARAM w,LPARAM l){
    if(msg==taskbarMessage && taskbarMessage){registered=false;tray(true);return 0;}
    switch(msg){
    case WM_SNAPSHOT:
        if(monitor&&!quitting){
            auto next=monitor->take();
            const bool redraw=!loaded||snapshot.error!=next.error||snapshot.rows!=next.rows;
            snapshot=std::move(next);loaded=true;
            if(redraw)rebuild();
        }
        return 0;
    case reopenMessage:
        if(w==1||w==2)setLanguage(w==1?Language::Chinese:Language::English,false);
        if(monitor)show();
        return 0;
    case trayMessage:
        switch(LOWORD(l)){
        case NIN_SELECT:case NIN_KEYSELECT:toggle();break;
        case WM_CONTEXTMENU:{
            POINT pt{GET_X_LPARAM(w),GET_Y_LPARAM(w)};
            if(pt.x==-1&&pt.y==-1)GetCursorPos(&pt);
            menu(pt);break;
        }}
        return 0;
    case WM_TIMER:
        if(w==retryTimer)tray(true);
        else if(w==scheduleTimer&&!preview&&automatic&&update::configured){
            SetTimer(window,scheduleTimer,15*60*1000,nullptr);
            if(!captured&&update::due(settings,nowMs()))checkUpdates(false);
        }else if(w==updateTimer&&!captured)finishUpdate();
        return 0;
    case WM_HOTKEY:if(w==1)toggle();return 0;
    case WM_SETTINGCHANGE:case WM_THEMECHANGED:case WM_SYSCOLORCHANGE:
        if(language==Language::System&&zh!=useChinese(language))setLanguage(language,false);
        theme();return 0;
    case WM_DISPLAYCHANGE:case WM_DPICHANGED:
        if(monitor&&IsWindowVisible(window)){position();layout(true);}
        return 0;
    case WM_POWERBROADCAST:if(w==PBT_APMRESUMEAUTOMATIC&&monitor)monitor->request(true);return TRUE;
    case WM_DRAWITEM:draw(*reinterpret_cast<DRAWITEMSTRUCT*>(l));return TRUE;
    case WM_COMMAND: if(HIWORD(w)==BN_CLICKED)command(LOWORD(w));return 0;
    case WM_ERASEBKGND:return 1;
    case WM_PAINT:paint();return 0;
    case WM_MOUSEWHEEL:page(GET_WHEEL_DELTA_WPARAM(w)>0?-1:1);return 0;
    case WM_ACTIVATE:
        if(LOWORD(w)==WA_INACTIVE&&!preview&&!captured&&IsWindowVisible(window)&&!quitting)hide();
        break;
    case WM_CLOSE:if(preview)DestroyWindow(window);else hide();return 0;
    case WM_DESTROY:
        quitting=true;
        if(hotkey)UnregisterHotKey(window,1);
        if(registered)Shell_NotifyIconW(NIM_DELETE,&note);
        registered=false;
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(window,msg,w,l);
}
int launch(const Paths& paths,bool preview,bool background,std::optional<bool> language,bool updated) {
    auto name=preview?previewClass:appClass;
    auto gate=std::wstring(L"Local\\")+name;
    // An update starts the replacement before the old tray exits so that a
    // failed CreateProcess can still restore the original executable.
    if(updated){
        for(int i=0;i<600;++i){
            auto old=OpenMutexW(SYNCHRONIZE,FALSE,gate.c_str());
            if(!old)break;
            CloseHandle(old);
            Sleep(50);
        }
    }
    HANDLE handle=CreateMutexW(nullptr,FALSE,gate.c_str());
    const bool running=GetLastError()==ERROR_ALREADY_EXISTS;
    if(!handle)return 1;
    std::unique_ptr<std::remove_pointer_t<HANDLE>,decltype(&CloseHandle)> mutex(handle,CloseHandle);
    GUI gui(paths,preview,language);
    if(running){
        for(int i=0;i<20;++i){
            if(auto h=FindWindowW(name,nullptr)){
                DWORD pid=0;GetWindowThreadProcessId(h,&pid);
                if(pid)AllowSetForegroundWindow(pid);
                if(!background)PostMessageW(h,reopenMessage,language?(*language?1:2):0,0);
                return 0;
            }
            Sleep(50);
        }
        return 1;
    }
    WNDCLASSEXW wc{};
    wc.cbSize=sizeof(wc);wc.lpfnWndProc=GUI::proc;wc.hInstance=gui.instance;
    wc.lpszClassName=name;wc.hCursor=LoadCursorW(nullptr,IDC_ARROW);
    wc.hIcon=LoadIconW(gui.instance,MAKEINTRESOURCEW(1));wc.style=CS_DROPSHADOW;
    if(!RegisterClassExW(&wc))return 1;
    if(!CreateWindowExW((preview?WS_EX_APPWINDOW:WS_EX_TOOLWINDOW)|WS_EX_TOPMOST,name,preview?L"Mochi Preview":L"Mochi",
        WS_POPUP|WS_CLIPCHILDREN,0,0,1,1,nullptr,nullptr,gui.instance,&gui))return 1;
    gui.init();
    if(!background)gui.show();
    MSG msg{};
    while(GetMessageW(&msg,nullptr,0,0)>0){
        if(msg.message==WM_KEYDOWN&&gui.key(msg.wParam))continue;
        if(msg.message==WM_MOUSEMOVE&&IsWindowVisible(gui.window)){
            auto id=GetParent(msg.hwnd)==gui.window?GetDlgCtrlID(msg.hwnd):-1;
            if(id!=gui.hover){
                if(gui.controls.contains(gui.hover))InvalidateRect(gui.controls.at(gui.hover),nullptr,FALSE);
                gui.hover=id;
                if(id>=0)InvalidateRect(msg.hwnd,nullptr,FALSE);
            }
        }
        TranslateMessage(&msg);DispatchMessageW(&msg);
    }
    gui.monitor.reset();
    return 0;
}
} // namespace
int runApp(const Paths& paths,bool preview,bool background,std::optional<bool> language,bool updated){
    CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
    INITCOMMONCONTROLSEX common{sizeof(common),ICC_STANDARD_CLASSES};
    InitCommonControlsEx(&common);
    ULONG_PTR token{};
    Gdiplus::GdiplusStartupInput startup;
    if(Gdiplus::GdiplusStartup(&token,&startup,nullptr)!=Gdiplus::Ok)return 1;
    int result=launch(paths,preview,background,language,updated);
    Gdiplus::GdiplusShutdown(token);
    CoUninitialize();
    return result;
}
}
