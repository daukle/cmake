execute_process(COMMAND "${CMAKE_COMMAND}" "-DROOT=${ROOT}" "-DCMAKE=${CMAKE_COMMAND}" -P "${ROOT}/nested.cmake"
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ${CMAKE_COMMAND} -E make_directory ${WORK} COMMAND_ERROR_IS_FATAL ANY)
