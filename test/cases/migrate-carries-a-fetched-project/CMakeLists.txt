cmake_minimum_required(VERSION 3.24)
project(fetching LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(archive "${beside}/dep-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${archive}" CMakeLists.txt dep.c dep.h
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/dep" COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${archive}" digest)

include(FetchContent)
FetchContent_Declare(dep URL "${archive}" URL_HASH SHA256=${digest} DOWNLOAD_EXTRACT_TIMESTAMP ON)
set(DEP_ANSWER 42)
set(UNRELATED_SETTING 1)
FetchContent_MakeAvailable(dep)

add_executable(app main.c)
add_library(extra STATIC extra/extra.c)
target_include_directories(extra PUBLIC extra/include)
target_link_libraries(app PRIVATE dep::dep extra)
