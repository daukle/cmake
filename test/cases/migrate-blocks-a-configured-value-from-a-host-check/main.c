#include <stdio.h>
#include "config.h"

int main(void) {
#ifdef HAVE_STDIO_H
    printf("checked\n");
#endif
    return 0;
}
