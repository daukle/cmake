add_test(NAME script COMMAND ${CMAKE_COMMAND} -DTOOL=$<TARGET_FILE:tool> -DDATA=${PROJECT_SOURCE_DIR}/data
         -DWORK=${CMAKE_CURRENT_BINARY_DIR}/work -P ${CMAKE_CURRENT_SOURCE_DIR}/check.cmake)
add_test(NAME loads COMMAND tool $<TARGET_FILE:plugin>)
add_test(NAME same COMMAND ${CMAKE_COMMAND} -E compare_files ${PROJECT_SOURCE_DIR}/data/input.txt
         ${PROJECT_SOURCE_DIR}/data/input.txt)
add_test(NAME scan COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR} -P ${CMAKE_CURRENT_SOURCE_DIR}/scan.cmake)
