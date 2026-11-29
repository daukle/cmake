cmake_minimum_required(VERSION 3.20)
project(both LANGUAGES C CXX)
add_library(parts STATIC b.cpp a.c)
set_target_properties(parts PROPERTIES C_STANDARD 11 CXX_STANDARD 17)
target_compile_options(parts PRIVATE
  $<$<COMPILE_LANGUAGE:C>:$<IF:$<C_COMPILER_ID:MSVC>,/W4,-Wshadow>>
  $<$<COMPILE_LANGUAGE:CXX>:$<IF:$<CXX_COMPILER_ID:MSVC>,/W3,-Wextra>>)
add_executable(app main.c)
target_link_libraries(app PRIVATE parts)
