cmake_minimum_required(VERSION 3.20)
project(expressed LANGUAGES C)
enable_testing()
add_executable(app main.c)
add_test(NAME prints COMMAND app print)
set_tests_properties(prints PROPERTIES PASS_REGULAR_EXPRESSION "ready;done [0-9]+" FAIL_REGULAR_EXPRESSION "error"
                     RUN_SERIAL ON)
add_test(NAME skips COMMAND app skip)
set_tests_properties(skips PROPERTIES SKIP_RETURN_CODE 77)
