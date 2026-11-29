cmake_minimum_required(VERSION 3.20)
project(script LANGUAGES C)
add_executable(app main.c)
add_custom_target(hello COMMAND ${CMAKE_COMMAND} -E echo hi)
