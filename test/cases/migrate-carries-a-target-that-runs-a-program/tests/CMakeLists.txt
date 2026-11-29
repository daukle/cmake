function(add_run TEST_TARGET)
  add_custom_target(run-${TEST_TARGET}
    COMMAND $<TARGET_FILE:${TEST_TARGET}> ${PROJECT_SOURCE_DIR}/data/input.txt
    DEPENDS ${TEST_TARGET}
    WORKING_DIRECTORY ${PROJECT_BINARY_DIR}
    COMMENT "running ${TEST_TARGET}"
    VERBATIM)
endfunction()

add_executable(reader reader.c)
add_run(reader)
add_custom_target(reader-here COMMAND $<TARGET_FILE:reader> ${PROJECT_SOURCE_DIR}/data/input.txt DEPENDS reader USES_TERMINAL)
