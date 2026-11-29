#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
  if (argc != 2 || strcmp(argv[1], "marked") != 0) return 1;
  FILE *marker = fopen("marker.txt", "w");
  if (marker == NULL) return 1;
  fputs(argv[1], marker);
  return fclose(marker) == 0 ? 0 : 1;
}
