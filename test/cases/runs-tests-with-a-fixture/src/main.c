#include <stdio.h>
#include <string.h>

static const char *FIXTURE_FILE = "fixture.txt";

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    if (strcmp(argv[1], "create") == 0) {
        FILE *file = fopen(FIXTURE_FILE, "w");
        if (file == NULL) return 1;
        fputs("ready", file);
        return fclose(file) == 0 ? 0 : 1;
    }
    if (strcmp(argv[1], "check") == 0) {
        FILE *file = fopen(FIXTURE_FILE, "r");
        if (file == NULL) return 1;
        fclose(file);
        return 0;
    }
    if (strcmp(argv[1], "remove") == 0) return remove(FIXTURE_FILE) == 0 ? 0 : 1;
    return 2;
}
