cmake_minimum_required(VERSION 3.20)
project(app VERSION 1.0.0 LANGUAGES C)
message(STATUS "daukle: C compiler ${CMAKE_C_COMPILER_ID} ${CMAKE_C_COMPILER_VERSION} at ${CMAKE_C_COMPILER}")

include(FetchContent)
block()
  set(ABSL_ENABLE_INSTALL "ON" CACHE BOOL "" FORCE)
  set(ABSL_BUILD_TESTING "OFF")
  set(ABSL_PROPAGATE_CXX_STD "ON")
  FetchContent_Declare(absl URL "https://github.com/abseil/abseil-cpp/archive/20250512.1.tar.gz" URL_HASH "SHA256=deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef")
  FetchContent_MakeAvailable(absl)
endblock()
block()
  FetchContent_Declare(tool URL "https://example.test/tool.tar.gz" URL_HASH "SHA256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
  FetchContent_MakeAvailable(tool)
endblock()

file(GLOB DAUKLE_SOURCES CONFIGURE_DEPENDS
     "${CMAKE_CURRENT_SOURCE_DIR}/../../../src/*.c"
)

add_executable(app ${DAUKLE_SOURCES})
set_target_properties(app PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/bin>")
target_link_libraries(app PRIVATE absl::strings)
