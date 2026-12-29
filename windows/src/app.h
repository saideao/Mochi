#pragma once
#include "model.h"
#include <optional>
namespace mochi {
int runApp(const Paths& paths,bool preview,bool background,std::optional<bool> language,bool updated);
}
