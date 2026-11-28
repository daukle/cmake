#include <stdio.h>

int main(void) {
    char word[32] = "";
    FILE *file = fopen(SAMPLE_PATH, "r");
    if (file == NULL) return 1;
    if (fscanf(file, "%31s", word) != 1) word[0] = '\0';
    fclose(file);
    printf("version %s read %s\n", VERSION_TEXT, word);
    return 0;
}
