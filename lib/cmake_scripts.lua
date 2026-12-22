--- CMake's `-E` commands that start no other program, of those `cmake -E help` of 4.4.3 lists.
local SELF_CONTAINED_COMMANDS = {}
for name in string.gmatch([[
  bin2c capabilities cat compare_files copy copy_directory copy_directory_if_different copy_directory_if_newer
  copy_if_different copy_if_newer create_hardlink create_symlink echo echo_append environment false make_directory
  md5sum sha1sum sha224sum sha256sum sha384sum sha512sum remove remove_directory rename rm sleep tar touch
  touch_nocreate true
]], "%S+") do SELF_CONTAINED_COMMANDS[name] = true end

local function is_self_contained_command(name)
  return SELF_CONTAINED_COMMANDS[name] == true
end

return { is_self_contained_command = is_self_contained_command }
