#!/bin/bash
# Build ProcessManager, install it to /Applications, and make it launch as root
# (setuid) so clicking the Dock icon runs the whole app with euid 0.
#
# Re-run this after every rebuild — building resets the executable's ownership.
set -euo pipefail

APP="/Applications/ProcessManager.app"
BIN="$APP/Contents/MacOS/ProcessManager"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

cd "$PROJECT_DIR"

echo "==> Building Release app…"
xcodebuild -project ProcessManager.xcodeproj -scheme ProcessManager \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath build

echo "==> Installing to $APP …"
rm -rf "$APP"
cp -R "build/Build/Products/Release/ProcessManager.app" "$APP"

echo "==> Clearing quarantine (so setuid is honored, no App Translocation)…"
xattr -dr com.apple.quarantine "$APP" || true

echo "==> Setting setuid root on the executable (needs your password once)…"
sudo chown root:wheel "$BIN"
sudo chmod 4755 "$BIN"

echo ""
echo "Done. Launch ProcessManager from the Dock — the banner should read"
echo "'Running as root — full process control' (euid 0)."
