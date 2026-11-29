cmake_minimum_required(VERSION 3.20)
project(x LANGUAGES C)
add_library(x STATIC x.c)
target_include_directories(x PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
