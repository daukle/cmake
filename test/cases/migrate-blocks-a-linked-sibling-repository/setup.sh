# Exits 77, the harness's word for a skip, where the host refuses a link.
rm -rf ../linked-sibling-repository
mv other ../linked-sibling-repository
mkdir siblings
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) MSYS_NO_PATHCONV=1 cmd /c mklink /J 'siblings\other' '..\linked-sibling-repository' ;;
  *) ln -s ../../linked-sibling-repository siblings/other ;;
esac || { echo "this host refuses a link"; exit 77; }
