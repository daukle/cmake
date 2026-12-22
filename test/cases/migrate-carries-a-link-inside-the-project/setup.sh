mkdir .git
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) MSYS_NO_PATHCONV=1 cmd /c mklink /J cmake 'tools\cmake' ;;
  *) ln -s tools/cmake cmake ;;
esac || { echo "this host refuses a link"; exit 77; }
