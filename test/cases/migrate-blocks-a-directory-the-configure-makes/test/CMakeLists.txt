file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/own)
add_test(NAME writes COMMAND app ${PROJECT_BINARY_DIR}/results/r.txt)
add_test(NAME near COMMAND app own/r.txt)
