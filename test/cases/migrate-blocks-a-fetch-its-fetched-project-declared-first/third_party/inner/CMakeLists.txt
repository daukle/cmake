cmake_minimum_required(VERSION 3.20)
project(inner LANGUAGES C)
add_library(inner STATIC inner.c)
target_include_directories(inner PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
