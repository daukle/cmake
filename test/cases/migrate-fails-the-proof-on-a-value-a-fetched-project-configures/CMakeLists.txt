cmake_minimum_required(VERSION 3.24)
project(fetching LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(archive "${beside}/dep-dep-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${archive}" CMakeLists.txt dep.c dep_config.h.in
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/dep" COMMAND_ERROR_IS_FATAL ANY)

include(FetchContent)
FetchContent_Declare(dep URL "${archive}")
set(DEP_SIZE big)
FetchContent_MakeAvailable(dep)

add_executable(app main.c)
target_link_libraries(app PRIVATE dep)
