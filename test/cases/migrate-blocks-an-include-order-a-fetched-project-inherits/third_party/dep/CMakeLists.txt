cmake_minimum_required(VERSION 3.20)
project(dep LANGUAGES C)
add_library(dep STATIC dep.c)
target_include_directories(dep PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
