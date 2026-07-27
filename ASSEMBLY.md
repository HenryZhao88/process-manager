# ProcessManager — Build & Install

The whole app builds from the command line with SwiftPM — **no Xcode project needed**.
`ProcessCore/` is the tested engine; `App/` is the SwiftUI executable that links it.

## Build + run (as your user)
```
./scripts/build-app.sh        # SwiftPM build → assembles dist/ProcessManager.app (ad-hoc signed)
open dist/ProcessManager.app  # launches it
```
Runs as you: shows the live tree, kills your **own** processes. Root processes will show a
permission alert (that's the pre-setuid signal). The banner is red ("Not root…").

## Install as a root Dock app
```
./scripts/install.sh
```
This builds, copies to `/Applications/ProcessManager.app`, clears quarantine, and sets the
executable **setuid root** (`sudo chown root:wheel` + `sudo chmod 4755` — prompts for your
password once). Then launch **ProcessManager** from the Dock/Launchpad: the banner turns green
("Running as root — full process control") and you can kill/inspect **any** process.

If you've already run `build-app.sh` and just need the root bit on the installed copy:
```
sudo chown root:wheel /Applications/ProcessManager.app/Contents/MacOS/ProcessManager
sudo chmod 4755 /Applications/ProcessManager.app/Contents/MacOS/ProcessManager
```

**Re-run `install.sh` after every rebuild** — building resets the executable's ownership.

## What you should see (Definition of Done)
- Normal windowed app in the Dock (no menu-bar icon).
- Live process tree refreshing ~1s: PID / name / CPU% / memory / user columns.
- Root rows tinted; new processes flash green, exiting flash red; unreadable (other-user)
  stats show "—".
- Search box filters by name/PID, keeping matched processes' ancestors visible.
- Right-click → Terminate / Kill; works on any process once running as root.

## Project layout
```
ProcessCore/   Swift package — the tested engine (bridge, sampling, tree, diff, store, kill, search). `cd ProcessCore && swift test`
App/           Swift package — SwiftUI executable target `ProcessManager`, depends on ProcessCore
scripts/       build-app.sh (build+bundle+sign), install.sh (+ /Applications + setuid root)
docs/          design spec + implementation plan
```

## Known follow-ups (non-blocking)
- A cosmetic `NSTableView` reentrancy warning appears on rapid refreshes (SwiftUI List backing
  store). Harmless today; worth stabilizing later (throttle refresh / row identity).
- Deferred minors listed in `.superpowers/sdd/2026-07-26-process-tree-kill/progress.md`
  (8192-PID buffer growth, extra negative-path tests).

## On the setuid approach (as you chose)
Running the whole app as root is a large attack surface and can be fragile across macOS
updates or signing changes — re-run `install.sh` if a launch stops elevating. Deliberate
choice for a personal tool; the robust alternative (a tiny root helper) is in the git history.
