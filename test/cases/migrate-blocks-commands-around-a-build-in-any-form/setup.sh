cat > ../after-a-build.cmake <<'MODULE'
macro(after_a_build target)
  add_custom_command(TARGET ${target} PRE_LINK COMMAND ${CMAKE_COMMAND} -E echo linking)
endmacro()
MODULE
