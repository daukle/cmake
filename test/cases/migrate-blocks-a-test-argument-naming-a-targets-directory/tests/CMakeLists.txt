add_executable(tool ../main.c)
add_test(NAME loads COMMAND tool --beside=$<TARGET_FILE_DIR:tool>)
