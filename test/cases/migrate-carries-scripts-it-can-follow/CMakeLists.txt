cmake_minimum_required(VERSION 3.20)
project(understood LANGUAGES C)
enable_testing()
add_executable(app main.c)
add_test(NAME follows COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR} -DTOOL=$<TARGET_FILE:app>
         -P ${PROJECT_SOURCE_DIR}/test/follows.cmake)
