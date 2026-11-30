#!/bin/sh
set -eu

# Beside the sandbox rather than inside it, because daukle refuses a generated file carrying the
# project root, and the url lands verbatim in CMakeLists.txt.
archive="$(cd .. && pwd)/dep-$(basename "$(pwd)").tar.gz"
tar -czf "$archive" -C dep .

if command -v sha256sum >/dev/null 2>&1; then
  digest=$(sha256sum "$archive" | cut -d' ' -f1)
else
  digest=$(shasum -a 256 "$archive" | cut -d' ' -f1)
fi

case $(uname -s) in
  MINGW*|MSYS*|CYGWIN*) archive=$(cygpath -m "$archive") ;;
esac

sed -e "s|@URL@|$archive|" -e "s|@SHA256@|$digest|" daukle.toml > daukle.toml.new
mv daukle.toml.new daukle.toml
