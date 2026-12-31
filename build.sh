#!/bin/zsh
# Builds EdgePad.app into ~/Applications. Uses only Apple's own tools.
set -e
cd "${0:A:h}"
OUT="$HOME/Applications/EdgePad.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/EdgePad.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WORK/EdgePad.iconset"

xcrun swiftc -O -swift-version 5 -target arm64-apple-macos14 Sources/*.swift -o "$APP/Contents/MacOS/EdgePad"
"$APP/Contents/MacOS/EdgePad" --self-test

for s in 16 32 128 256 512; do
  "$APP/Contents/MacOS/EdgePad" --icon "$WORK/EdgePad.iconset/icon_${s}x${s}.png" --pixels $s
  "$APP/Contents/MacOS/EdgePad" --icon "$WORK/EdgePad.iconset/icon_${s}x${s}@2x.png" --pixels $((s * 2))
done
iconutil -c icns "$WORK/EdgePad.iconset" -o "$APP/Contents/Resources/EdgePad.icns"

cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.kantor.edgepad</string>
<key>CFBundleName</key><string>EdgePad</string>
<key>CFBundleExecutable</key><string>EdgePad</string>
<key>CFBundleIconFile</key><string>EdgePad</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.2</string>
<key>CFBundleVersion</key><string>3</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P

# Set EDGEPAD_SIGN to a certificate's code to use it. Otherwise it is signed for this Mac only.
codesign --force --sign "${EDGEPAD_SIGN:--}" "$APP"
codesign --verify --strict "$APP"
mkdir -p "$HOME/Applications"
[[ -d "$OUT" ]] && rm -rf "$OUT"
mv "$APP" "$OUT"
echo "Built $OUT"
