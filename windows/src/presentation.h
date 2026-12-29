#pragma once
#include "model.h"
#include <array>

namespace mochi {
struct Row {
    std::wstring key;
    Session session;
    std::vector<Target> choices;
    Icon icon;
    bool openOnly = false;
    bool gone = false;
    bool operator==(const Row&) const = default;
};
struct Summary {
    Status top = Status::Idle;
    std::array<int,6> counts{};
    void add(Status status);
    std::wstring text(bool zh) const;
};
const wchar_t* label(Status status, bool zh);
const wchar_t* agentName(Agent agent, bool desktop = false);
std::wstring projectName(const Session& session);
std::wstring subtitle(const Row& row, bool zh);
std::wstring rowStatus(const Row& row, bool zh);
void orderRows(std::vector<Row>& rows);
std::vector<Row> updateInPlace(std::vector<Row> old, std::vector<Row> next);
Status displayed(const Session& session, int64_t seen);
} // namespace mochi
