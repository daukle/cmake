cmake_minimum_required(VERSION 3.20)
project(perinclude LANGUAGES C CXX)
add_executable(app a.c b.cpp)
set_source_files_properties(a.c PROPERTIES INCLUDE_DIRECTORIES ${CMAKE_CURRENT_SOURCE_DIR}/inc)
