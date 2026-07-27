#!/bin/bash
# Build ProcessManager, install to /Applications, and make the bundled CLI helper
# setuid-root so the (normal, user-level) GUI can kill/inspect any process.
#
# macOS forbids setuid GUI apps, so ONLY the tiny non-GUI helper is setuid — the
# app itself runs as you. Re-run after every rebuild (build resets ownership).
# The two `sudo` lines prompt for your password once.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="/Applications/ProcessManager.app"
HELPER="$APP/Contents/Helpers/pmhelper"

# 1. Build the .app bundle (+ helper) — no Xcode needed.
./scripts/build-app.sh

# 2. Install into /Applications.
echo "==> Installing to $APP …"
rm -rf "$APP"
cp -R "dist/ProcessManager.app" "$APP"

# 3. Clear quarantine so the setuid bit is honored (no App Translocation).
xattr -dr com.apple.quarantine "$APP" || true

# 4. Make ONLY the CLI helper setuid root (the GUI stays user-level).
echo "==> Setting setuid root on the helper (enter your password if prompted)…"
sudo chown root:wheel "$HELPER"
sudo chmod 4755 "$HELPER"

echo ""
echo "Done. Launch ProcessManager from the Dock / Launchpad."
echo "The banner should read 'Full control — root helper installed'."
