#include <stdio.h>
#include "version.h"

int main(void) {
    printf("version [%s %d %s %s]\n", APP_VERSION, APP_MAJOR, APP_CODENAME, APP_LITERAL);
    return 0;
}
