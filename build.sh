#!/bin/bash
# Builds the app into ~/Applications. Test build: ./build.sh <folder> -D TEST (clicks through itself on launch)
# Redraw the icon: swift icon.swift /tmp/i && iconutil -c icns /tmp/i/AppIcon.iconset -o AppIcon.icns
set -euo pipefail
cd "$(dirname "$0")"
app="${1:-$HOME/Applications}/Reroll.app"; shift || true
rm -rf "$app/Contents"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
parts=$(mktemp -d); trap 'rm -rf "$parts"' EXIT
for chip in arm64 x86_64; do swiftc -O -target $chip-apple-macos14 "$@" main.swift Bubble.swift -o "$parts/$chip"; done
lipo -create "$parts/arm64" "$parts/x86_64" -output "$app/Contents/MacOS/reroll"
cp router.sh AppIcon.icns "$app/Contents/Resources/"
for file in lang/*.strings; do
  folder="$app/Contents/Resources/$(basename "$file" .strings).lproj"
  mkdir "$folder"
  cp "$file" "$folder/Localizable.strings"
  cp "$file" "$folder/InfoPlist.strings" # for the local network prompt
done
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.herrhofner.reroll</string>
<key>CFBundleName</key><string>Reroll</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>reroll</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Reroll finds your router, reads the current IP and asks it to reconnect.</string>
</dict></plist>
P
codesign --force --options runtime --sign - "$app"
echo "Done: $app"
