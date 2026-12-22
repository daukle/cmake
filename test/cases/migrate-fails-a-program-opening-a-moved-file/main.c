#include <stdio.h>

int main(void) {
    FILE *file = fopen("CMakeLists.txt", "rb");
    if (file == NULL) {
        printf("cannot open CMakeLists.txt\n");
        return 1;
    }
    fclose(file);
    return 0;
}
