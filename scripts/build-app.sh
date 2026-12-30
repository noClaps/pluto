#!/bin/sh
# Builds build/Pluto.app.
set -eu
cd "$(dirname "$0")/.."
app=build/Pluto.app
bin=$(swift build -c release --show-bin-path)
cargo build --release
# For size, which measured as fast as for speed. Swift's checks for overlapping access cost a few percent of both.
# Exporting only `main` leaves out all other names. SwiftPM warns about `-no_exported_symbols`, which does the same.
swift build -c release -Xswiftc -Osize -Xswiftc -enforce-exclusivity=unchecked \
    -Xlinker -exported_symbol -Xlinker _main -Xlinker -no_function_starts
"$bin/LanguageTool" icons languages.json build/icons

# Nothing that an earlier version brought along may stay.
/bin/rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/symbols
strip -o "$app/Contents/MacOS/Pluto" "$bin/Pluto"
cp Resources/Info.plist "$app/Contents/"
rsync -a --exclude sources.json build/icons "$bin/SwaTex_SwaTexRender.bundle" Resources/icon/ Resources/math \
    Resources/terminal Resources/pluto Resources/emmet.js Resources/emmet-LICENSE "$app/Contents/Resources/"
codesign --force --sign - "$app"

# What scripts/crash.sh needs to name the lines a crash went through, for the last ten builds. The warnings left out are
# about parts that the optimizer removed.
symbols=build/symbols/$(dwarfdump --uuid "$bin/Pluto" | awk '{ print $2 }').dSYM
dsymutil "$bin/Pluto" -o "$symbols" 2>/dev/null
touch "$symbols"
ls -dt build/symbols/*.dSYM | tail -n +11 | xargs /bin/rm -rf
echo "Built $app"
