cmake_minimum_required(VERSION 3.24)
project(fetching LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(first "${beside}/dep-one-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${first}" CMakeLists.txt dep.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/one" COMMAND_ERROR_IS_FATAL ANY)
set(second "${beside}/dep-two-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${second}" CMakeLists.txt dep.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/two" COMMAND_ERROR_IS_FATAL ANY)

include(FetchContent)
FetchContent_Declare(dep URL "${first}")
FetchContent_Declare(dep URL "${second}")
FetchContent_MakeAvailable(dep)

add_executable(app main.c)
target_link_libraries(app PRIVATE dep)
