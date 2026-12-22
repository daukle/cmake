#include <stdio.h>

int main(int argc, char **argv) {
    for (int index = 1; index < argc; index++) {
        FILE *file = fopen(argv[index], "rb");
        if (file == NULL) {
            printf("missing %s\n", argv[index]);
            return 1;
        }
        fclose(file);
    }
    return 0;
}
