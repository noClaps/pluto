#!/bin/sh
# Compiles Resources/Pluto.icon into Resources/icon, which is kept in the repository because only Xcode can make it.
# Run this after changing the icon.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build Resources/icon
xcrun actool Resources/Pluto.icon --compile Resources/icon --platform macosx --minimum-deployment-target 27.0 \
    --app-icon Pluto --output-partial-info-plist build/icon.plist >/dev/null
