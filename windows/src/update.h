#pragma once
#include "feed.h"
#include "release.h"
#include <cstdint>
#include <string>

namespace mochi::update {
inline constexpr bool configured=sizeof(MOCHI_UPDATE_FEED)>1 && sizeof(MOCHI_UPDATE_KEY)>1;
bool due(const std::wstring& settings,int64_t now);
void recordCheck(const std::wstring& settings,int64_t now);

// Call only for a user-confirmed release from feed::check. The successor
// waits for the old single-instance gate to disappear before it starts.
enum class Install { Started, Invalid, Unwritable, Failed, RestoreFailed };
Install install(const feed::Release&,const feed::Bytes&);
}
