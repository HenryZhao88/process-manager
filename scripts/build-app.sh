#!/bin/bash
# Build ProcessManager entirely from the command line (no Xcode) and assemble a
# Dock-launchable, ad-hoc-signed .app bundle in dist/.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="dist/ProcessManager.app"
BIN_SRC="App/.build/release/ProcessManager"

echo "==> Building Release executable (SwiftPM)…"
swift build -c release --package-path App

echo "==> Assembling $APP …"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN_SRC" "$APP/Contents/MacOS/ProcessManager"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Compiling setuid helper (pmhelper)…"
cc -O2 -Wall -o "$APP/Contents/Helpers/pmhelper" \
  helper/pmhelper.c helper/pmsession.c helper/pmscan.c helper/pmmem.c
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>ProcessManager</string>
    <key>CFBundleDisplayName</key><string>ProcessManager</string>
    <key>CFBundleIdentifier</key><string>com.processmanager.app</string>
    <key>CFBundleExecutable</key><string>ProcessManager</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>LSUIElement</key><false/>
</dict>
</plist>
PLIST

echo "==> Ad-hoc signing…"
codesign --force --sign - --identifier com.processmanager.pmhelper "$APP/Contents/Helpers/pmhelper"
codesign --force --sign - --identifier com.processmanager.app "$APP"

echo "Built: $ROOT/$APP"
