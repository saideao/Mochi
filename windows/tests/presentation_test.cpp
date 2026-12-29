#include "presentation.h"
#include <stdexcept>
#include <string>
using namespace mochi;
void check(bool success) { if(!success)throw std::runtime_error("presentation regression"); }
int main(){
    Summary summary;
    summary.add(Status::Question);summary.add(Status::Working);summary.add(Status::Approval);
    check(summary.top==Status::Approval && summary.counts[4]==1);
    check(summary.text(true)==L"1 等批准  ·  1 运行中");
    check(summary.text(false)==L"1 for approval  ·  1 working");
    Row a,b,c;
    a.key=L"a";b.key=L"b";c.key=L"c";
    a.session.status=Status::Working;b.session.status=Status::Question;
    c.session.status=Status::Approval;
    std::vector<Row> sorted={a,b,c};
    orderRows(sorted);check(sorted[0].key==c.key && sorted[1].key==b.key);
    auto frozen=updateInPlace({a,b},{c,a});
    check(frozen[0].key==L"a" && frozen[1].gone && frozen[2].key==L"c");
    a.session.cwd=LR"(C:\工作区\项目甲\)";
    check(projectName(a.session)==L"项目甲");
    a.session.since=1000;a.session.status=Status::Done;
    check(displayed(a.session,11000)==Status::Done && displayed(a.session,11001)==Status::Idle);
    b.session.prompt=true;
    check(displayed(b.session,15000)==Status::Maybe);
    for(int i=0;i<6;++i)check(std::wstring(label(Status(i),true))!=label(Status(i),false));
}
