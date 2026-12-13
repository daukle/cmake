#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *name;
    if (argc < 2) return 1;
    name = strrchr(argv[1], '/');
    printf("%s\n", name != NULL ? name + 1 : argv[1]);
    return 0;
}
