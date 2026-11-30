cmake_minimum_required(VERSION 3.24)
project(removing LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(archive "${beside}/dep-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${archive}" CMakeLists.txt dep.c dep.h
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/dep" COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${archive}" digest)

add_definitions(-DDEP_ANSWER=42 -DDEP_EXTRA=1)
remove_definitions(-DDEP_EXTRA=1)
include(FetchContent)
FetchContent_Declare(dep URL "${archive}" URL_HASH SHA256=${digest} DOWNLOAD_EXTRACT_TIMESTAMP ON)
FetchContent_MakeAvailable(dep)

add_executable(app main.c)
target_link_libraries(app PRIVATE dep::dep)
