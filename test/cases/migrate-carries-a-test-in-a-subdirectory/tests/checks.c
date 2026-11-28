#include <stdio.h>
#include <string.h>

#ifdef _WIN32
#include <direct.h>
#define current_directory _getcwd
#else
#include <unistd.h>
#define current_directory getcwd
#endif

int main(void) {
  char directory[4096];
  if (current_directory(directory, sizeof directory) == NULL) return 1;
  size_t length = strlen(directory);
  if (length < 6) return 1;
  const char *tail = directory + length - 6;
  return (strcmp(tail, "/tests") == 0 || strcmp(tail, "\\tests") == 0) ? 0 : 1;
}
