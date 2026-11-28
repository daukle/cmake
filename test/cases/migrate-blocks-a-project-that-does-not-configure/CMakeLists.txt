cmake_minimum_required(VERSION 3.20)
project(unconfigured LANGUAGES C)
find_package(DaukleNoSuchPackage REQUIRED)
add_executable(app main.c)
