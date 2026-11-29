cmake_minimum_required(VERSION 3.20)
project(shell LANGUAGES C)
add_executable(app main.c)
add_custom_target(run-app COMMAND $<TARGET_FILE:app> a&b DEPENDS app)
