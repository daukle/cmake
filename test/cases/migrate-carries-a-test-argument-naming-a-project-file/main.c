#include <stdio.h>

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    FILE *file = fopen(argv[1], "r");
    if (file == NULL) return 1;
    fclose(file);
    return 0;
}
