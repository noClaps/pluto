#!/bin/sh
# Builds build/Pluto.app.
set -eu
cd "$(dirname "$0")/.."
[ -d Grammars/repos ] || scripts/fetch-grammars.sh
cargo build --release --manifest-path core/Cargo.toml
swift build -c release --product Pluto
app=build/Pluto.app
# Nothing that an earlier version brought along may stay.
/bin/rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Pluto "$app/Contents/MacOS/Pluto"
rsync -a --delete Resources/queries Resources/icons Resources/math Resources/terminal Resources/preview Resources/pluto Resources/emmet.js Resources/emmet-LICENSE "$app/Contents/Resources/"
cp -R .build/release/SwaTex_SwaTexRender.bundle "$app/Contents/Resources/"
cp Grammars/pins.txt "$app/Contents/Resources/grammar-pins.txt"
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
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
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
