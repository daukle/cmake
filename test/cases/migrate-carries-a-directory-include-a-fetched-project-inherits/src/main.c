#include <stdio.h>

#include "dep.h"
#include "late.h"

int main(void) {
    printf("answer %d %s\n", dep_answer() * LATE, dep_origin());
    return 0;
}
