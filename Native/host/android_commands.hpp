#pragma once
#include <vime/host.h>
#include "dictionary.hpp"

namespace vime {
// Android asks for readings as plain text, not a state frame.
std::string lookup_reading(const vime_host *host, bool japanese, std::string_view text);
std::string glide_words(const vime_host *host, std::span<const vime_point> trace, const vime_point *keys);
}
