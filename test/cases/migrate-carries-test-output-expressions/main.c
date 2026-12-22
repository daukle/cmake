#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "skip") == 0) return 77;
    if (argc > 1 && strcmp(argv[1], "quoted") == 0) return printf("say \"hi\"") < 0;
    if (argc > 1 && strcmp(argv[1], "listed") == 0) return printf("a;b") < 0;
    if (argc > 1 && strcmp(argv[1], "print") != 0) return printf("%s", argv[1]) < 0;
    printf("ready\ndone 3\n");
    return 0;
}
