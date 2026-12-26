#!/bin/zsh
# Builds build/MacGlass.app from source. Does not install or start anything.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=io.github.ihsieh31.macglass
APP=build/MacGlass.app

swift build -c release --product MacGlass 2>&1 | grep -E 'error|warning|Compiling|Build complete' | tail -5
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MacGlass "$APP/Contents/MacOS/MacGlass"
# Debug information would carry the names of folders on the computer that built it.
strip -S -x "$APP/Contents/MacOS/MacGlass"
cp -R Web "$APP/Contents/Resources/Web"

# A new version number is what makes the iPad replace the page it keeps offline.
VERSION=$(cd Web && find . -type f ! -name '.*' | LC_ALL=C sort | xargs shasum | shasum | cut -c1-12)
sed -i '' "s/const VERSION = 'dev'/const VERSION = '$VERSION'/" "$APP/Contents/Resources/Web/sw.js" "$APP/Contents/Resources/Web/js/main.js"
grep -q "$VERSION" "$APP/Contents/Resources/Web/sw.js"
grep -q "$VERSION" "$APP/Contents/Resources/Web/js/main.js"

ICONS=$(mktemp -d)/MacGlass.iconset
mkdir -p "$ICONS"
for s in 16 32 128 256 512; do
  sips -z $s $s Web/icons/icon-512.png --out "$ICONS/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); (( d <= 512 )) && sips -z $d $d Web/icons/icon-512.png --out "$ICONS/icon_${s}x${s}@2x.png" >/dev/null || true
done
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/MacGlass.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>MacGlass</string>
<key>CFBundleDisplayName</key><string>MacGlass</string>
<key>CFBundleExecutable</key><string>MacGlass</string>
<key>CFBundleIconFile</key><string>MacGlass</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>讓家裡的 HomePod 能在這台 Mac 睡眠時代為應答，並在 iPad 連線時把它喚醒。</string>
<key>NSBonjourServices</key><array><string>_macglass._tcp</string></array>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# The fixed requirement lets macOS recognise a rebuilt app, so its permissions carry over.
codesign --force --sign - --identifier "$ID" -r="designated => identifier \"$ID\"" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (web $VERSION)"
