cmake_minimum_required(VERSION 3.20)
project(app VERSION 1.0.0 LANGUAGES C)
message(STATUS "daukle: C compiler ${CMAKE_C_COMPILER_ID} ${CMAKE_C_COMPILER_VERSION} at ${CMAKE_C_COMPILER}")

get_filename_component(DAUKLE_PROJECT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../.." ABSOLUTE)
file(WRITE "${CMAKE_BINARY_DIR}/include/info.h" [[#define DATA "]] "${CMAKE_BINARY_DIR}" [[/data"
#define ROOT "]] "${DAUKLE_PROJECT_ROOT}" [["
]])
file(WRITE "${CMAKE_BINARY_DIR}/vendor/include/brackets.txt" [==[

holds ]] and ]=] inside
]==])
file(WRITE "${CMAKE_BINARY_DIR}/empty.txt" "")

file(GLOB DAUKLE_SOURCES CONFIGURE_DEPENDS
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.c"
)

add_executable(app ${DAUKLE_SOURCES})
set_target_properties(app PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/bin>")
target_include_directories(app PRIVATE
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../include"
     "${CMAKE_BINARY_DIR}/include"
)
target_include_directories(app SYSTEM PRIVATE
     "${CMAKE_BINARY_DIR}/vendor/include"
)
