cmake_minimum_required(VERSION 3.24)
project(fetching LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(pinned "${beside}/dep-x-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${pinned}" CMakeLists.txt x.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/x" COMMAND_ERROR_IS_FATAL ANY)
set(other "${beside}/dep-otherx-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${other}" CMakeLists.txt x.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/otherx" COMMAND_ERROR_IS_FATAL ANY)
set(outer "${beside}/dep-a-${here}.tar.gz")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar czf "${outer}" CMakeLists.txt a.c
                WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/a" COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${pinned}" pinned_digest)

include(FetchContent)
FetchContent_Declare(x URL "${pinned}" URL_HASH SHA256=${pinned_digest})
FetchContent_Declare(a URL "${outer}")
set(OTHER_X_ARCHIVE "${other}")
FetchContent_MakeAvailable(a)
FetchContent_MakeAvailable(x)

add_executable(app main.c)
target_link_libraries(app PRIVATE a x)
