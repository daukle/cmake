cmake_minimum_required(VERSION 3.20)
project(asother LANGUAGES C CXX)
add_executable(app main.c x.c)
set_source_files_properties(x.c PROPERTIES LANGUAGE CXX)
