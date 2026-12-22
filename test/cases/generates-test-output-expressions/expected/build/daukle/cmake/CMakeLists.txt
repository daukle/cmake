cmake_minimum_required(VERSION 3.20)
project(app VERSION 1.0.0 LANGUAGES C)
message(STATUS "daukle: C compiler ${CMAKE_C_COMPILER_ID} ${CMAKE_C_COMPILER_VERSION} at ${CMAKE_C_COMPILER}")

file(GLOB DAUKLE_SOURCES CONFIGURE_DEPENDS
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.c"
)

add_executable(app ${DAUKLE_SOURCES})
set_target_properties(app PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/bin>")

enable_testing()
add_test(NAME prints COMMAND app)
set_tests_properties(prints PROPERTIES RUN_SERIAL ON PASS_REGULAR_EXPRESSION "ready;done [0-9]+;^ok\$;(1\\.2);say \"hi\";a\;b;[^\;]+x\\\\" FAIL_REGULAR_EXPRESSION "error" SKIP_RETURN_CODE 77)
