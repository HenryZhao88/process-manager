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

## Enable full control (root helper)
macOS forbids setuid on GUI apps, so the **app runs as you** and a tiny bundled CLI helper
(`Contents/Helpers/pmhelper`) is made **setuid-root** to do privileged operations (kill any
process; later: memory read/write). One command does it:
```
./scripts/install.sh
```
This builds, copies to `/Applications/ProcessManager.app`, clears quarantine, and sets the
**helper** setuid root (`sudo chown root:wheel` + `sudo chmod 4755` — prompts for your password
once). Then launch **ProcessManager** from the Dock/Launchpad: the banner turns green
("Full control — root helper installed") and you can kill **any** process.

If you've already run `build-app.sh` and just need the setuid bit on the installed copy:
```
sudo chown root:wheel /Applications/ProcessManager.app/Contents/Helpers/pmhelper
sudo chmod 4755 /Applications/ProcessManager.app/Contents/Helpers/pmhelper
```

**Re-run `install.sh` after every rebuild** — building resets the helper's ownership.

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

## On the helper approach
macOS blocks setuid GUI apps (AppKit exits with "running setugid(), which is not allowed"),
so the whole app cannot be root. Instead the GUI runs as you and shells out to the setuid-root
`pmhelper` CLI for privileged ops — a genuine root process, but a small, auditable one. It has
no caller authentication (any local user who runs it can kill any process); fine for a personal
single-user machine, not for distribution. Re-run `install.sh` after rebuilds.
