#!/bin/sh
# Builds Pluto and puts it in Applications, in place of the one that is there.
#   scripts/install.sh [another folder]
set -eu
to=$(cd "${1:-/Applications}" && pwd)
cd "$(dirname "$0")/.."
scripts/build-app.sh
# Next to the old one first and in full, so that nothing is lost if copying fails.
new=$(mktemp -d "$to/.pluto-XXXXXX")
trap '/bin/rm -rf "${new:?}"' EXIT
ditto build/Pluto.app "$new/Pluto.app"
codesign --verify --strict "$new/Pluto.app"
if [ -e "$to/Pluto.app" ]; then mv "$to/Pluto.app" "$new/old.app"; fi
if ! mv "$new/Pluto.app" "$to/Pluto.app"; then
    if [ -e "$new/old.app" ]; then mv "$new/old.app" "$to/Pluto.app"; fi
    exit 1
fi
echo "Installed $to/Pluto.app"
if pgrep -qx Pluto; then echo "Pluto is open. Quit it and open it again to use the new version."; fi
