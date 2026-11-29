cmake_minimum_required(VERSION 3.24)
project(fetching LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(first "${beside}/dep-a-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${first}" CMakeLists.txt a.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/a" COMMAND_ERROR_IS_FATAL ANY)
set(second "${beside}/dep-b-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${second}" CMakeLists.txt b.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/b" COMMAND_ERROR_IS_FATAL ANY)

include(FetchContent)
FetchContent_Declare(a URL "${first}")
FetchContent_Declare(b URL "${second}")
set(SHARED_FLAG ON CACHE BOOL "" FORCE)
FetchContent_MakeAvailable(a)
unset(SHARED_FLAG CACHE)
FetchContent_MakeAvailable(b)

add_executable(app main.c)
target_link_libraries(app PRIVATE a b)
