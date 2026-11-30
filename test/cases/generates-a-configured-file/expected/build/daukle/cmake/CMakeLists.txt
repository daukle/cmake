cmake_minimum_required(VERSION 3.20)
project(app VERSION 1.0.0 LANGUAGES C)
message(STATUS "daukle: C compiler ${CMAKE_C_COMPILER_ID} ${CMAKE_C_COMPILER_VERSION} at ${CMAKE_C_COMPILER}")

block()
  set(APP_NAME [[say "hi" ${x}]])
  set(APP_VERSION "1.2.3")
  set(EMPTY "")
  configure_file("${CMAKE_CURRENT_SOURCE_DIR}/../../../src/version.h.in" "${CMAKE_BINARY_DIR}/include/version.h" @ONLY)
endblock()
block()
  configure_file("${CMAKE_CURRENT_SOURCE_DIR}/../../../config.h.in" "${CMAKE_BINARY_DIR}/config.h")
endblock()

file(GLOB DAUKLE_SOURCES CONFIGURE_DEPENDS
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.c"
)

add_executable(app ${DAUKLE_SOURCES})
set_target_properties(app PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/bin>")
target_include_directories(app PRIVATE
     "${CMAKE_BINARY_DIR}/include"
)
