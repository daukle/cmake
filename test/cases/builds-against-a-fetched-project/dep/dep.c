#include "dep.h"

int dep_answer(void) { return DEP_ANSWER; }

const char *dep_volume(void) {
#ifdef DEP_LOUD
    return "loud";
#else
    return "quiet";
#endif
}
