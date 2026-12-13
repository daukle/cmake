cmake_minimum_required(VERSION 3.20)
project(reconfiguring LANGUAGES C)
enable_testing()
add_executable(app main.c)
add_test(NAME again COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR} -DWORK=${CMAKE_CURRENT_BINARY_DIR}/again
         -P ${PROJECT_SOURCE_DIR}/again.cmake)
