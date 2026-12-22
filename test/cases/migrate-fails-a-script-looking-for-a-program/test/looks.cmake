file(GLOB found "${CMAKE_BINARY_DIR}/out/app*")
if(NOT found)
  message(FATAL_ERROR "no out/app and no out/app.exe")
endif()
