case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) echo "a symbolic link needs a right this host may not give"; exit 77 ;;
esac
