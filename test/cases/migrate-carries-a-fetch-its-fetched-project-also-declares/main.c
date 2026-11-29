#include <stdio.h>

const char *x_origin(void);
int a_value(void);

int main(void) {
    printf("x %s %d\n", x_origin(), a_value());
    return 0;
}
