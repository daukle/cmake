#ifdef _WIN32
__declspec(dllexport)
#endif
int plugin_answer(void) { return 42; }
