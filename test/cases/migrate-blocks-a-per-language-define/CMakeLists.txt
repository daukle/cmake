cmake_minimum_required(VERSION 3.20)
project(perdefine LANGUAGES C CXX)
add_executable(app a.c b.cpp)
set_source_files_properties(a.c PROPERTIES COMPILE_OPTIONS -DA=1)
