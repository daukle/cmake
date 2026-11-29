#include <stdio.h>

int outer_value(void);
int inner_value(void);

int main(void) {
    printf("value %d\n", outer_value() + inner_value());
    return 0;
}
