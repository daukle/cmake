#include <stdio.h>
#include "config.h"

#ifdef HAVE_FEATURE
#define FEATURE "feature"
#else
#define FEATURE "none"
#endif

#if defined(HAVE_MISSING) || defined(HAVE_INDENTED)
#define MISSING "present"
#else
#define MISSING "absent"
#endif

int main(void) {
    printf("defined [%s %s level=%d fast=%d slow=%d]\n", FEATURE, MISSING, LEVEL, USE_FAST, USE_SLOW);
    return 0;
}
