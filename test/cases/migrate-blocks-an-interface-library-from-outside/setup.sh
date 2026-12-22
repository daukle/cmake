rm -rf ../outside-interface
mkdir ../outside-interface
printf 'add_library(outside INTERFACE)\ntarget_compile_definitions(outside INTERFACE FROM_OUTSIDE)\n' > ../outside-interface/CMakeLists.txt
