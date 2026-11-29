constexpr int doubled(int value) { return value * 2; }

extern "C" int from_cpp() { return doubled(4) / 2; }
