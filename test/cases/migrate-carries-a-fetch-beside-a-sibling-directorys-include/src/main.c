#include <stdio.h>

#include "dep.h"

int main(void) {
    printf("answer %d %s\n", dep_answer(), dep_origin());
    return 0;
}
