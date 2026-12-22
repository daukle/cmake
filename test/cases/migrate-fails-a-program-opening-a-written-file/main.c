#include <stdio.h>

int main(void) {
    FILE *file = fopen("in.txt", "rb");
    if (file == NULL) {
        printf("cannot open in.txt\n");
        return 1;
    }
    fclose(file);
    return 0;
}
