#pragma once

#include "model.h"

namespace mochi {
std::vector<Target> enumerateTargets();
std::vector<Target> candidates(const Session& session, const std::vector<Target>& windows);
bool directMatch(const Session& session, const Target& target);
bool activateTarget(const Target& target);

// True means Windows accepted a dispatch to the registered Codex app.
bool openCodexThread(const std::wstring& id);
bool codexThreadHandlerAvailable();

// Set agent on a copy of a terminal target for the agent icon. Leave it
// Unknown to request the terminal's own icon in the window picker.
Icon loadIcon(const Target& target, int size);
} // namespace mochi
