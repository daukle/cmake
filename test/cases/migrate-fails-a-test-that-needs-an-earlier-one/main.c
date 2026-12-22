#include <stdio.h>
#include <string.h>

static int holds(const char *name) {
    FILE *file = fopen(name, "rb");
    if (file == NULL) {
        printf("cannot open %s\n", name);
        return 0;
    }
    fclose(file);
    return 1;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "make") == 0) {
        FILE *file = fopen("made.txt", "wb");
        return file == NULL || fclose(file) != 0;
    }
    if (!holds("made.txt")) return 1;
    return holds("left.txt") ? 0 : 1;
}
