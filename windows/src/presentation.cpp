#include "presentation.h"
#include <algorithm>

namespace mochi {
const wchar_t* label(Status status, bool zh) {
    constexpr const wchar_t* cn[]{ L"空闲", L"运行中", L"已完成", L"可能在等你", L"等你回答", L"等你批准" };
    constexpr const wchar_t* en[]{ L"Idle", L"Working", L"Done", L"May need you", L"Needs input", L"Needs approval" };
    return (zh ? cn : en)[static_cast<size_t>(status)];
}
const wchar_t* agentName(Agent agent, bool desktop) {
    switch (agent) {
    case Agent::Codex: return L"Codex";
    case Agent::Claude: return desktop ? L"Claude" : L"Claude Code";
    case Agent::Antigravity: return L"Antigravity";
    default: return L"Mochi";
    }
}
std::wstring projectName(const Session& s) {
    auto end = s.cwd.find_last_not_of(L"/\\");
    if (end == std::wstring::npos) return {};
    auto start = s.cwd.find_last_of(L"/\\", end) + 1;
    auto name = s.cwd.substr(start,end-start+1);
    if (name.size()==2 && name.back()==L':') return {};
    for(auto& ch:name) if(ch < 32 || (ch>=0x202a && ch<=0x202e)) ch=L' ';
    return name;
}
std::wstring subtitle(const Row& row, bool zh) {
    const auto& s=row.session;
    auto p=projectName(s);
    std::wstring host;
    if (s.origin==Origin::Desktop) host = zh ? L"桌面版" : L"Desktop";
    else if (row.choices.size()==1) host=row.choices.front().name;
    else if (s.origin==Origin::Editor) host = zh ? L"编辑器" : L"Editor";
    else if (s.origin==Origin::Terminal) host = zh ? L"终端" : L"Terminal";
    if (row.choices.size()>1) host=std::to_wstring(row.choices.size())+(zh ? L" 个窗口" : L" windows");
    if (row.choices.empty() && !row.openOnly) host=zh ? L"未定位窗口" : L"Window not found";
    if (p.empty()) return host;
    return host.empty() ? p : p+L"  ·  "+host;
}
std::wstring rowStatus(const Row& r,bool zh) {
    if (r.gone) return zh ? L"已关闭" : L"Closed";
    if (r.openOnly) return zh ? L"已打开" : L"Open";
    return label(r.session.status,zh);
}
void Summary::add(Status status) {
    top=std::max(top,status);
    ++counts[static_cast<size_t>(status)];
}
std::wstring Summary::text(bool zh) const {
    if (top==Status::Idle) return label(top,zh);
    constexpr const wchar_t* cn[]{L"",L"运行中",L"已完成",L"可能在等",L"等回答",L"等批准"};
    constexpr const wchar_t* en[]{L"",L"working",L"done",L"may need you",L"need input",L"for approval"};
    auto part=[&](Status s){
        auto i=static_cast<size_t>(s);
        return std::to_wstring(counts[i])+L" "+(zh?cn:en)[i];
    };
    auto message=part(top);
    if (top!=Status::Working && counts[1]) message+=L"  ·  "+part(Status::Working);
    return message;
}
void orderRows(std::vector<Row>& rows) {
    std::stable_sort(rows.begin(),rows.end(),[](auto& a,auto& b){
        if (a.session.status!=b.session.status) return a.session.status>b.session.status;
        if (a.session.since!=b.session.since) return a.session.since>b.session.since;
        return a.key<b.key;
    });
}
// Don't let a foreground change reassign an open numeric shortcut.
std::vector<Row> updateInPlace(std::vector<Row> old, std::vector<Row> next) {
    for(auto& slot:old){
        auto i=std::find_if(next.begin(),next.end(),[&](auto& r){return slot.key==r.key;});
        if (i==next.end()) {slot.gone=true;slot.choices.clear();}
        else {slot=std::move(*i);next.erase(i);}
    }
    for(auto& r:next)old.push_back(std::move(r));
    return old;
}
Status displayed(const Session& s,int64_t seen) {
    if (seen-s.since>10000){
        if (s.status==Status::Done) return Status::Idle;
        if (s.prompt && s.status>=Status::Question) return Status::Maybe;
    }
    return s.status;
}
}
