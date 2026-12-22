# Checks the files of this project (not CMakeLists.txt), and never runs cmake -S on it.
include(${CMAKE_CURRENT_LIST_DIR}/shared.cmake)
set(RUNNER ${CMAKE_COMMAND})
execute_process(COMMAND ${RUNNER} -DFILE=${ROOT}/main.c -P ${ROOT}/test/nested.cmake COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ${TOOL} ${ROOT}/main.c COMMAND_ERROR_IS_FATAL ANY)
message(STATUS "no project (yet) in CMakeLists.txt")
