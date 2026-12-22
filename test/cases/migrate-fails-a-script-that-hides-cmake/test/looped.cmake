foreach(name RUNNER)
  set(${name} cmake)
endforeach()
execute_process(COMMAND ${RUNNER} . -B ${WORK} WORKING_DIRECTORY ${ROOT} COMMAND_ERROR_IS_FATAL ANY)
