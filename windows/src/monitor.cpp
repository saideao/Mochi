#include "monitor.h"
#include "observer.h"
#include "sessions.h"
#include "targets.h"
#include <algorithm>
#include <map>
#include <objbase.h>
#include <utility>

namespace mochi {
Monitor::Monitor(HWND target, Paths config, bool sample)
    : window(target),paths(std::move(config)),preview(sample),thread([this]{
        CoInitializeEx(nullptr,COINIT_MULTITHREADED);
        try {run();} catch(...) {Snapshot s;s.error=true;publish(std::move(s));}
        CoUninitialize();
    }) {}
Monitor::~Monitor(){
    {std::lock_guard lock(mutex); stopping=true;}
    wake.notify_one();
    thread.join();
}
void Monitor::request(bool full,std::wstring focus,int64_t since){
    std::lock_guard lock(mutex);
    refresh=true;fullScan|=full;
    if(!focus.empty()){chosen=std::move(focus);chosenSince=since;}
    wake.notify_one();
}
void Monitor::publish(Snapshot next){
    std::lock_guard lock(mutex);
    result=std::move(next);
    if(!posted&&!stopping) posted=PostMessageW(window,WM_SNAPSHOT,0,0)!=FALSE;
}
Snapshot Monitor::take(){
    std::lock_guard lock(mutex);
    posted=false;
    return std::move(result);
}
namespace {
struct Cache {
    struct Item {std::wstring file; Icon icon;};
    std::map<Agent,Item> icons;
    std::vector<Target> windows;
    Icon get(Agent agent) {
        Target source;
        for(const auto& t:windows) if(t.agent==agent){source=t;break;}
        source.agent=agent;
        auto [it,fresh]=icons.try_emplace(agent);
        auto& current=it->second;
        if(fresh || current.file!=source.exe)current={source.exe,loadIcon(source,64)};
        return current.icon;
    }
};
std::wstring sessionKey(const Session& s){
    return std::to_wstring(static_cast<int>(s.agent))+L"/"+s.id;
}
}
void Monitor::run(){
    Cache cache;
    if(preview){
        cache.windows=enumerateTargets();
        Snapshot s;
        for(int i=0;i<3;++i){
            Row row;row.session.agent=Agent(i);
            row.session.status=i==0?Status::Approval:i==1?Status::Question:Status::Working;
            row.session.cwd=i==0?L"Mochi":i==1?L"Atlas":L"PaperLab";
            row.session.origin=i==1?Origin::Terminal:Origin::Desktop;
            row.session.id=L"example";
            row.key=sessionKey(row.session);
            Target t;t.name=i==1?L"Windows Terminal":agentName(Agent(i),true);
            t.title=row.session.cwd;t.agent=i==1?Agent::Unknown:Agent(i);t.origin=row.session.origin;
            for(const auto& host:cache.windows){
                if(host.name==t.name){t.exe=host.exe;break;}
            }
            s.windows.push_back(t);row.choices.push_back(t);
            row.icon=cache.get(Agent(i));s.rows.push_back(std::move(row));
        }
        publish(std::move(s));return;
    }
    SessionReader reader(paths);
    const auto start=nowMs();
    Observer observer(paths,[this](bool full,auto hints){
        std::lock_guard lock(mutex);
        if(stopping)return;
        if(full||changed.size()+hints.size()>512)fullScan=true;
        if(!fullScan)for(auto& p:hints)changed.push_back(std::move(p));
        wake.notify_one();
    });
    std::map<std::wstring,int64_t> seen;
    std::wstring lastChosen;
    int64_t lastSince=0;
    ULONGLONG selectionDeadline=0;
    ULONGLONG nextDiscovery=0,nextWindows=0;
    int delay=0;
    bool backlog=false;
    for(;;){
        std::vector<std::filesystem::path> updates;
        bool full,targets;
        {
            std::unique_lock lock(mutex);
            wake.wait_for(lock,std::chrono::milliseconds(delay),[&]{return stopping||refresh||fullScan||!changed.empty();});
            if(stopping)return;
            updates.swap(changed);
            if(!chosen.empty()){
                lastChosen=std::exchange(chosen,{});
                lastSince=chosenSince;
                selectionDeadline=GetTickCount64()+15000;
            }
            if(GetTickCount64()>=selectionDeadline)lastChosen.clear();
            full=std::exchange(fullScan,false)||GetTickCount64()>=nextDiscovery;
            targets=std::exchange(refresh,false)||GetTickCount64()>=nextWindows;
        }
        if(full) nextDiscovery=GetTickCount64()+3600000;
        if(targets){cache.windows=enumerateTargets();nextWindows=GetTickCount64()+8000;}
        Snapshot s;
        s.windows=cache.windows;
        bool busy=false;
        const int64_t now=nowMs();
        const HWND front=GetForegroundWindow();
        std::array<bool,3> represented{};
        try {
            auto sessions=reader.scan(full,updates,now);
            backlog=reader.hasBacklog();
            std::map<HWND,int> owners;
            for(auto& session:sessions){
                if(session.agent==Agent::Unknown||session.status==Status::Idle)continue;
                if(session.status==Status::Done&&session.since<start-10000)continue;
                Row r;
                r.key=sessionKey(session);
                r.choices=candidates(session,cache.windows);
                if(r.choices.size()==1)++owners[r.choices[0].hwnd];
                r.session=std::move(session);
                s.rows.push_back(std::move(r));
            }
            for(auto& r:s.rows){
                auto& session=r.session;
                // A previous click cannot prove which tab is active on a later turn.
                const bool selected=r.key==lastChosen && session.since==lastSince;
                if(r.choices.size()==1 && front && r.choices[0].hwnd==front &&
                   (selected || (owners[front]==1 && session.origin==Origin::Desktop))){
                    seen[r.key]=now;
                    if(selected && now-session.since>10000)lastChosen.clear();
                }
                const auto it=seen.find(r.key);
                if(it!=seen.end())session.status=displayed(session,it->second);
                if(session.status==Status::Idle)continue;
                if(session.origin==Origin::Desktop&&!r.choices.empty())represented[static_cast<size_t>(session.agent)]=true;
                r.icon=cache.get(session.agent);
                busy=true;
            }
            std::erase_if(s.rows,[](const Row& r){return r.session.status==Status::Idle;});
            std::erase_if(seen,[&](const auto& p){return now-p.second>12*3600000;});
        } catch(...){s.error=true;backlog=false;}
        for(int i=0;i<3;++i){
            if(represented[i])continue;
            Row r;
            for(const auto& t:cache.windows)if(t.agent==Agent(i))r.choices.push_back(t);
            if(r.choices.empty())continue;
            r.key=L"open/"+std::to_wstring(i);
            r.openOnly=true;r.session.agent=Agent(i);r.session.origin=Origin::Desktop;r.icon=cache.get(Agent(i));
            s.rows.push_back(std::move(r));
        }
        orderRows(s.rows);
        publish(std::move(s));
        delay=backlog?10:busy?1200:5000;
    }
}
}
