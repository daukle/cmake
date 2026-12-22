if(NOT EXISTS "${ROOT}/main.c")
  message(FATAL_ERROR "no main.c under ${ROOT}")
endif()
