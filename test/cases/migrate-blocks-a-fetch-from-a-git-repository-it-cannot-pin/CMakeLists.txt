cmake_minimum_required(VERSION 3.24)
project(fetching LANGUAGES C)

get_filename_component(beside "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
get_filename_component(here "${CMAKE_CURRENT_SOURCE_DIR}" NAME)
set(repository "${beside}/dep-${here}")
file(REMOVE_RECURSE "${repository}")
file(COPY "${CMAKE_CURRENT_SOURCE_DIR}/third_party/dep/" DESTINATION "${repository}")
execute_process(COMMAND git init -q WORKING_DIRECTORY "${repository}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND git config user.name fixture WORKING_DIRECTORY "${repository}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND git config user.email fixture@example.invalid WORKING_DIRECTORY "${repository}"
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND git add . WORKING_DIRECTORY "${repository}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND git commit -q -m fixture
                WORKING_DIRECTORY "${repository}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND git rev-parse HEAD WORKING_DIRECTORY "${repository}" OUTPUT_VARIABLE commit
                OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)

include(FetchContent)
FetchContent_Declare(dep GIT_REPOSITORY "${repository}" GIT_TAG "${commit}")
set(DEP_ANSWER 42)
FetchContent_MakeAvailable(dep)

add_executable(app main.c)
target_link_libraries(app PRIVATE dep::dep)
