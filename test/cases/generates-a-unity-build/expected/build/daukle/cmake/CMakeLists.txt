cmake_minimum_required(VERSION 3.20)
project(app VERSION 1.0.0 LANGUAGES CXX)
message(STATUS "daukle: CXX compiler ${CMAKE_CXX_COMPILER_ID} ${CMAKE_CXX_COMPILER_VERSION} at ${CMAKE_CXX_COMPILER}")

file(GLOB DAUKLE_SOURCES CONFIGURE_DEPENDS
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/lib/*.cpp"
)

add_library(core ${DAUKLE_SOURCES})
set_target_properties(core PROPERTIES UNITY_BUILD ON UNITY_BUILD_BATCH_SIZE 2)
set_source_files_properties("${CMAKE_CURRENT_SOURCE_DIR}/../../../src/lib/slow.cpp" PROPERTIES SKIP_UNITY_BUILD_INCLUSION ON)

file(GLOB DAUKLE_SOURCES_2 CONFIGURE_DEPENDS
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.cpp"
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.cc"
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.cxx"
)

add_executable(app ${DAUKLE_SOURCES_2})
set_target_properties(app PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/bin>")
target_link_libraries(app PRIVATE core)
set_target_properties(app PROPERTIES UNITY_BUILD OFF)
