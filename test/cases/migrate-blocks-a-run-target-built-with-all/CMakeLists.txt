cmake_minimum_required(VERSION 3.20)
project(always LANGUAGES C)
add_executable(app main.c)
add_custom_target(run-app ALL COMMAND $<TARGET_FILE:app> DEPENDS app BYPRODUCTS out.txt)
