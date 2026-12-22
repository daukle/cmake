cmake_minimum_required(VERSION 3.20)
project(app VERSION 1.0.0 LANGUAGES C)
message(STATUS "daukle: C compiler ${CMAKE_C_COMPILER_ID} ${CMAKE_C_COMPILER_VERSION} at ${CMAKE_C_COMPILER}")

file(GLOB DAUKLE_SOURCES CONFIGURE_DEPENDS
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.c"
)

add_executable(tool ${DAUKLE_SOURCES})
set_target_properties(tool PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/bin>")

enable_testing()
add_test(NAME script COMMAND ${CMAKE_COMMAND} "-DTOOL=$<TARGET_FILE:tool>" "-DDATA=${CMAKE_CURRENT_SOURCE_DIR}/../../../data" "-P" "${CMAKE_CURRENT_SOURCE_DIR}/../../../tests/check.cmake")
add_test(NAME self COMMAND tool "$<TARGET_FILE:tool>" "--out=${CMAKE_BINARY_DIR}/out")
