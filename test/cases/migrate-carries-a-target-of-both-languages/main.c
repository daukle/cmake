int from_c(void);
int from_cpp(void);

int main(void) { return from_c() + from_cpp() == 7 ? 0 : 1; }
