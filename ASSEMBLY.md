# ProcessManager — Xcode Assembly Guide (Phase B/C)

The engine (`ProcessCore/`) is complete and tested (`cd ProcessCore && swift test` → all green).
This guide stands up the SwiftUI app around it and makes it a root, Dock-launchable app.
These steps need the Xcode GUI and one `sudo` command — they can't be scripted headlessly.

The app source files are already written in `ProcessManager/`; you'll create an Xcode
target and add them. `scripts/install.sh` handles the root install.

## 1. Point the toolchain at Xcode (once, if needed)
If `xcrun` errors about a missing SDK:
```
sudo xcode-select -s /Applications/Xcode.app
```

## 2. Create the app target
1. Xcode → File → New → Project → macOS → **App**.
2. Product Name: `ProcessManager`. Interface: **SwiftUI**. Language: **Swift**.
3. Save it into this repo root (so `ProcessManager.xcodeproj` sits next to `ProcessCore/` and `ProcessManager/`).
4. Delete the auto-generated `ContentView.swift` and `ProcessManagerApp.swift` Xcode made — you'll use the ones already in `ProcessManager/`.

## 3. Link the ProcessCore package
1. File → Add Package Dependencies → **Add Local…** → select the `ProcessCore/` folder.
2. Add the `ProcessCore` library product to the `ProcessManager` target (Frameworks, Libraries, and Embedded Content).

## 4. Add the app source files
Drag these existing files into the `ProcessManager` target (uncheck "Copy items" — they're already in place):
- `ProcessManager/ProcessManagerApp.swift`
- `ProcessManager/SamplerLoop.swift`
- `ProcessManager/ProcessTreeView.swift`
- `ProcessManager/KillCoordinator.swift`

## 5. Configure for setuid-root (critical)
In the `ProcessManager` target → **Signing & Capabilities**:
- **Remove App Sandbox** if present (a sandboxed app can't inspect/kill other processes).
- Set **Hardened Runtime → off** (it conflicts with setuid).
- Signing Certificate: **Sign to Run Locally** (ad-hoc) is fine for personal use.
- Confirm `Info.plist` has **no** `LSUIElement` key — you want a normal Dock app, not a menu-bar item.

## 6. Build and sanity-check (runs as *you*, not root yet)
- Build & Run from Xcode (⌘R). The window shows the live process tree.
- The banner will be **red** ("Not root…") because Xcode launches it as your user.
- Killing your *own* processes works; killing root processes shows the permission alert. That's expected pre-install.

## 7. Install as root and launch from the Dock
```
./scripts/install.sh
```
It builds Release, copies to `/Applications`, clears quarantine, and sets setuid root (asks your password once).
Then click **ProcessManager** in the Dock (or /Applications). The banner turns **green** ("Running as root") and you can kill *any* process.

Re-run `./scripts/install.sh` after any rebuild — building resets the executable's ownership.

## What you should see (Definition of Done)
- Normal windowed app in the Dock (no menu-bar icon).
- Live process tree refreshing ~1s: PID / name / CPU% / memory / user columns.
- Root rows tinted; new processes flash green, exiting processes flash red; unreadable
  (other-user) stats show "—".
- Search box filters by name/PID, keeping matched processes' ancestors visible.
- Right-click → Terminate / Kill works on any process once running as root.

## Known follow-ups (deferred, non-blocking)
See `.superpowers/sdd/2026-07-26-process-tree-kill/progress.md` for the deferred-minor list
(e.g. 8192-PID buffer growth, extra negative-path tests). None affect normal operation.

## Heads-up on the setuid approach (as chosen)
Running the whole app as root is a large attack surface and can be fragile across macOS
updates or signing changes — re-run `install.sh` if a launch stops elevating. This was a
deliberate choice for a personal power tool; the robust alternative (a tiny root helper) is
documented in the git history if you ever want to switch.
