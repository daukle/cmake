#include <stdio.h>

#include "answer.h"

int main(int argc, char **argv) {
    FILE *file = argc == 2 ? fopen(argv[1], "r") : NULL;
    if (file == NULL) return 1;
    fclose(file);
    return ANSWER == 42 ? 0 : 1;
}
