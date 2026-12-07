#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
PAKET_DIR="$(cd "$DIR/.." && pwd)"
cd "$DIR"

echo "=== 1. Kompiliere ClaudeVideoStudio (Release via SwiftPM) ==="
swift build -c release -Xswiftc -debug-prefix-map -Xswiftc "$DIR=."

BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/ClaudeVideoStudio"
if [ ! -f "$BIN" ]; then
  echo "FEHLER: Binary nicht gefunden unter $BIN" >&2
  exit 1
fi

APP="$PAKET_DIR/Claude Video Studio.app"
echo "=== 2. Erzeuge App-Bundle → $APP ==="
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/ClaudeVideoStudio"
strip "$APP/Contents/MacOS/ClaudeVideoStudio" 2>/dev/null || true
chmod +x "$APP/Contents/MacOS/ClaudeVideoStudio"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>Claude Video Studio</string>
  <key>CFBundleDisplayName</key>
  <string>Claude Video Studio</string>
  <key>CFBundleIdentifier</key>
  <string>com.claudevideostudio.app</string>
  <key>CFBundleVersion</key>
  <string>1.0</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleExecutable</key>
  <string>ClaudeVideoStudio</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Claude Video Studio Timeline</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.json</string>
        <string>public.folder</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

echo "=== 3. Ad-hoc Signierung ==="
codesign --force --deep --sign - "$APP"
echo "✓ Fertig: $APP"
