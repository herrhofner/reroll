#!/bin/bash
# Builds the app into ~/Applications. Test build: ./build.sh <folder> -D TEST (clicks through itself on launch)
# Redraw the icon: swift icon.swift /tmp/i && iconutil -c icns /tmp/i/AppIcon.iconset -o AppIcon.icns
set -euo pipefail
cd "$(dirname "$0")"
folder=${1:-$HOME/Applications}
if (( $# )); then shift; fi
mkdir -p -- "$folder"
folder=$(cd -- "$folder" && pwd -P)
target="$folder/Reroll.app"
if [[ -L $target ]] || { [[ -e $target ]] &&
  [[ $(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist" 2>/dev/null) != io.github.herrhofner.reroll ]]; }; then
  echo "Refusing to replace an unexpected target at $target" >&2
  exit 1
fi

# Stage on the destination volume so that a failed build leaves the installed app intact.
parts=$(mktemp -d "$folder/.reroll.XXXXXXXX")
app="$parts/Reroll.app"
installed=0
cleanup() {
  if [[ -d $parts/previous.app && $installed == 0 ]]; then
    if [[ -e $target ]] || ! mv "$parts/previous.app" "$target"; then
      echo "Previous app saved in $parts/previous.app" >&2
      return
    fi
  fi
  rm -rf "$parts"
}
trap cleanup EXIT
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
for chip in arm64 x86_64; do swiftc -O -target $chip-apple-macos14 "$@" main.swift Bubble.swift -o "$parts/$chip"; done
lipo -create "$parts/arm64" "$parts/x86_64" -output "$app/Contents/MacOS/reroll"
cp router.sh AppIcon.icns "$app/Contents/Resources/"
for file in lang/*.strings; do
  translation="$app/Contents/Resources/$(basename "$file" .strings).lproj"
  mkdir "$translation"
  cp "$file" "$translation/Localizable.strings"
  cp "$file" "$translation/InfoPlist.strings" # for the local network prompt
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
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Reroll finds your router, reads the current IP and asks it to reconnect.</string>
</dict></plist>
P
codesign --force --options runtime --sign - "$app"
codesign --verify --strict --all-architectures "$app"
if [[ -e $target ]]; then mv "$target" "$parts/previous.app"; fi
mv "$app" "$target"
installed=1
echo "Done: $target"
