#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "skip") == 0) return 77;
    printf("ready\ndone 3\n");
    return 0;
}
