#pragma once
#include <vime/vime.h>
#include <string>

namespace vime {
// Presentation helpers shared by the Swift and JNI adapters.
std::string chinese_literal(const vime_session *session);
vime_status adjust_range(vime_session *session, int delta);
std::string kana_range(const vime_session *session);
std::string kana_suffix(const vime_session *session, uint32_t consumed);
}
