#!/bin/sh
# Builds Pluto and puts it in Applications, in place of the one that is there.
#   scripts/install.sh [another folder]
set -eu
to=$(cd "${1:-/Applications}" && pwd)/Pluto.app
cd "$(dirname "$0")/.."
scripts/build-app.sh
/bin/rm -rf "$to"
ditto build/Pluto.app "$to"
echo "Installed $to"
if pgrep -qx Pluto; then echo "Pluto is open. Quit it and open it again to use the new version."; fi
