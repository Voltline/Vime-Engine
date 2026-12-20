#include "study.h"

extern "C" void study_force(int enabled) {
  study::mode = enabled ? "force" : "base";
}
