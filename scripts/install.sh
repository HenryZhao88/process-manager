#!/bin/bash
# Build ProcessManager, install to /Applications, and make it launch as root
# (setuid) so clicking the Dock icon runs the whole app with euid 0.
#
# Re-run after every rebuild — building resets the executable's ownership.
# The two `sudo` lines will prompt for your password once.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="/Applications/ProcessManager.app"
BIN="$APP/Contents/MacOS/ProcessManager"

# 1. Build the .app bundle (no Xcode needed).
./scripts/build-app.sh

# 2. Install into /Applications.
echo "==> Installing to $APP …"
rm -rf "$APP"
cp -R "dist/ProcessManager.app" "$APP"

# 3. Clear quarantine so the setuid bit is honored (no App Translocation).
xattr -dr com.apple.quarantine "$APP" || true

# 4. Make the main executable setuid root.
echo "==> Setting setuid root (enter your password if prompted)…"
sudo chown root:wheel "$BIN"
sudo chmod 4755 "$BIN"

echo ""
echo "Done. Launch ProcessManager from the Dock / Launchpad."
echo "The banner should read 'Running as root — full process control' (euid 0)."
