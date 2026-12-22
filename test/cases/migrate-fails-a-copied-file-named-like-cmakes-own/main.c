#include <sys/stat.h>

int main(int argc, char **argv) {
    struct stat found;
    return argc == 2 && stat(argv[1], &found) == 0 ? 0 : 1;
}
