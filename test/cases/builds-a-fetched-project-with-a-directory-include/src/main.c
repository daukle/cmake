#include <stdio.h>

#include "dep.h"
#include "leak.h"

#ifdef DEP_ANSWER
#error the directory define reached a project target declared after the fetch
#endif

int main(void) {
    printf("answer %d %s %d\n", dep_answer(), dep_origin(), LEAK_CHECKED);
    return 0;
}
