function(run)
  execute_process(COMMAND ${ARGN})
endfunction()
run(${CMAKE_COMMAND} ${ROOT})
