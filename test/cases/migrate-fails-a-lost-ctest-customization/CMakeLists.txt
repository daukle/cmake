cmake_minimum_required(VERSION 3.20)
project(understood LANGUAGES C)
enable_testing()
add_executable(app main.c)
file(WRITE ${PROJECT_BINARY_DIR}/CTestCustom.cmake
     "set(CTEST_CUSTOM_PRE_TEST [[\"${CMAKE_COMMAND}\" -E touch \"${PROJECT_BINARY_DIR}/before.txt\"]])\n")
add_test(NAME prepared COMMAND app ${PROJECT_BINARY_DIR}/before.txt)
