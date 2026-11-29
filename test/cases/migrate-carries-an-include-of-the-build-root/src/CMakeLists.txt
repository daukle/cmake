add_executable(app main.c)
target_include_directories(app PRIVATE ${CMAKE_BINARY_DIR} ${CMAKE_BINARY_DIR}/src)
add_test(NAME prints COMMAND app)
