macro(run)
  execute_process(${ARGV})
endmacro()
run(COMMAND ${CMAKE_COMMAND} ${ROOT})
