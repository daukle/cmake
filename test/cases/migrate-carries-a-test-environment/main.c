#include <stdlib.h>
#include <string.h>

int main(void) {
    const char *greeting = getenv("GREETING");
    return greeting != NULL && strcmp(greeting, "hello") == 0 ? 0 : 1;
}
