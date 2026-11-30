cmake_minimum_required(VERSION 3.20)
project(outside LANGUAGES C)
configure_file(version.h.in ${CMAKE_CURRENT_SOURCE_DIR}/version.h @ONLY)
add_executable(app main.c)
