#!/bin/sh
# Builds build/Pluto.app.
set -eu
cd "$(dirname "$0")/.."
cargo build --release --manifest-path core/Cargo.toml
# For size, which measured as fast as for speed. Swift's checks for overlapping access cost a few percent of both.
swift build -c release --product Pluto -Xswiftc -Osize -Xswiftc -enforce-exclusivity=unchecked \
    -Xlinker -exported_symbols_list -Xlinker /dev/null -Xlinker -no_function_starts
swift build -c release --product LanguageTool
"$(swift build -c release --show-bin-path)/LanguageTool" icons languages.json build/icons
app=build/Pluto.app
# Nothing that an earlier version brought along may stay.
/bin/rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
program=$(swift build -c release --show-bin-path)/Pluto
strip -o "$app/Contents/MacOS/Pluto" "$program"
# What scripts/crash.sh needs to name the lines a crash went through, for the last builds. Its warnings are about parts
# that the optimizer removed.
symbols=build/symbols/$(dwarfdump --uuid "$program" | awk '{ print $2 }').dSYM
mkdir -p build/symbols
dsymutil "$program" -o "$symbols" 2>/dev/null
touch "$symbols"
ls -dt build/symbols/*.dSYM | tail -n +11 | while read -r old; do /bin/rm -rf "$old"; done
rsync -a --delete --exclude sources.json build/icons Resources/math Resources/terminal Resources/pluto Resources/emmet.js Resources/emmet-LICENSE "$app/Contents/Resources/"
cp -R .build/release/SwaTex_SwaTexRender.bundle "$app/Contents/Resources/"
xcrun actool Resources/Pluto.icon --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 27.0 --app-icon Pluto --output-partial-info-plist build/icon.plist >/dev/null
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.pluto.Pluto</string>
<key>CFBundleName</key><string>Pluto</string>
<key>CFBundleExecutable</key><string>Pluto</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleIconFile</key><string>Pluto</string>
<key>CFBundleIconName</key><string>Pluto</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.folder</string><string>public.text</string><string>public.source-code</string></array>
</dict></array>
</dict></plist>
P
codesign --force --sign - "$app"
echo "Built $app"
