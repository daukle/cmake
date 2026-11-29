cmake_minimum_required(VERSION 3.24)
project(fetching LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(outer "${beside}/dep-outer-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${outer}" CMakeLists.txt outer.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/outer" COMMAND_ERROR_IS_FATAL ANY)
set(inner "${beside}/dep-inner-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${inner}" CMakeLists.txt inner.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/inner" COMMAND_ERROR_IS_FATAL ANY)

include(FetchContent)
set(INNER_ARCHIVE "${inner}")
FetchContent_Declare(outer URL "${outer}")
FetchContent_MakeAvailable(outer)
FetchContent_Declare(inner URL "${inner}")
FetchContent_MakeAvailable(inner)

add_executable(app main.c)
target_link_libraries(app PRIVATE outer inner)
