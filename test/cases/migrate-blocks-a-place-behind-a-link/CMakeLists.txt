cmake_minimum_required(VERSION 3.20)
project(understood LANGUAGES C)
enable_testing()
add_executable(app main.c)
file(CREATE_LINK ${PROJECT_SOURCE_DIR}/data ${PROJECT_BINARY_DIR}/data SYMBOLIC)
add_subdirectory(test)
add_custom_target(run-it COMMAND $<TARGET_FILE:app> ${PROJECT_BINARY_DIR}/data/in.txt DEPENDS app
                  WORKING_DIRECTORY ${PROJECT_SOURCE_DIR} VERBATIM)
