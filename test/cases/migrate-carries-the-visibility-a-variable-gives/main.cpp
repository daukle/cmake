int early();
int late();
int before();
int after();

int main() { return early() + late() + before() + after() == 10 ? 0 : 1; }
