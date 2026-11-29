#include <stdio.h>

int from_c(void);
int from_cpp(void);

int main(void) {
    printf("c=%d cpp=%d\n", from_c(), from_cpp());
    return 0;
}
