cmake_minimum_required(VERSION 3.20)
project(defined LANGUAGES C)
add_executable(app main.c)
target_compile_definitions(app PRIVATE VERSION_TEXT="1.9.5-dev" SAMPLE_PATH="${CMAKE_SOURCE_DIR}/data/sample.txt")
