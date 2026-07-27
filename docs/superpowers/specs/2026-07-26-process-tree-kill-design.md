# ProcessManager — Design: Live Process Tree + Kill (Slice 1)

**Date:** 2026-07-26
**Status:** Approved (pending final spec review)
**Platform:** macOS 26.x, Apple Silicon (arm64)

## Vision

A power-user process/system tool for macOS in the spirit of Process Hacker /
System Informer: a live, color-coded process **tree**, per-process resource
stats, and forceful **termination** of any process — including root and
other-user processes. This document specifies **Slice 1** only; later slices
(performance graphs, network/disk inspection, file-handle/dylib lookup, launchd
service management, run-as-user, raw memory inspection) build on the seams
established here.

### macOS reality (decisions baked in)

- **Privilege model:** notarizable app + a **root helper** (`SMAppService`
  daemon over XPC). System Integrity Protection (SIP) stays **ON**.
- **"Corrupt memory / remove from memory" ask:** on macOS, `SIGKILL` already
  performs the ultimate version — the kernel instantly reclaims every page the
  process owns; it cannot be caught, blocked, or ignored. There is no more
  effective kill. Memory *editing* is a later, separate feature (a
  debugger-style capability), NOT a kill mechanism, and is out of scope here.
- SIP-off is not required for Slice 1 and is deliberately avoided.

## Scope

### In scope (Slice 1)
- Enumerate all processes via `libproc`.
- Build a live process **tree** (parent → children), refreshed on a timer.
- Per-process columns: PID, name, CPU %, resident memory, user, status.
- **Color-coded highlighting:** root vs own-user tint; green flash for
  newly-appeared processes, red flash for exiting processes (Process Hacker
  style).
- Search / filter by name or PID.
- **Terminate (SIGTERM)** and **Kill (SIGKILL)** via right-click context menu.
- Kill routing: own-user processes killed directly; root/other-user processes
  killed through the signed root helper over XPC.
- Preserve tree expansion + selection state across refreshes.

### Out of scope (later slices)
Performance graphs; network connections; disk I/O totals; file-handle/dylib
lookup; launchd service management; run-as-user; raw memory read/write; stack
traces; Endpoint Security integration.

## Architecture (5 layers + helper)

```
┌─────────────────────────────────────────────────────────┐
│ UI (SwiftUI)  — tree, columns, colors, search, context   │
├─────────────────────────────────────────────────────────┤
│ Model (@Observable ProcessStore) — current tree, ui state│
├─────────────────────────────────────────────────────────┤
│ Tree + diff engine (pure Swift) — buildTree, diff, cpu%  │
├─────────────────────────────────────────────────────────┤
│ Sampler (Swift, background) — polls bridge, emits snaps  │
├─────────────────────────────────────────────────────────┤
│ ProcBridge (C / Obj-C) — libproc syscalls only           │
└─────────────────────────────────────────────────────────┘
            │ XPC (kill root/other-user only)
            ▼
┌─────────────────────────────────────────────────────────┐
│ ProcessManagerHelper — root LaunchDaemon (SMAppService)  │
│   XPC method: terminate(pid, auditToken-checked, signal) │
└─────────────────────────────────────────────────────────┘
```

### 1. ProcBridge (C / Obj-C module)
The only code that touches syscalls. Compiled as a module and exposed to Swift
via a module map / bridging header.

- `proc_listpids(PROC_ALL_PIDS, ...)` → all PIDs.
- `proc_pidinfo(pid, PROC_PIDTBSDINFO, ...)` → name, `pbi_ppid`, `pbi_uid`,
  status, start time.
- `proc_pidinfo(pid, PROC_PIDTASKINFO, ...)` → `pti_total_user` +
  `pti_total_system` (cumulative CPU ns), `pti_resident_size`,
  `pti_threadnum`.
- `proc_pidpath(pid, ...)` → executable path.
- Returns plain C structs / a flat array; no Swift types leak into C.

### 2. Sampler (Swift, background)
- `protocol ProcessSource { func sample() throws -> [ProcSnapshot] }`.
- `LibprocSource` implements it over ProcBridge. A `FixtureSource` implements it
  for tests.
- A `SamplerActor` drives a timer (default 1.0s, configurable) on a background
  executor, calls `sample()`, and hands results to the engine. Never blocks the
  main thread.

### 3. Tree + diff engine (pure Swift, no syscalls)
Two pure, fully-unit-tested functions:
- `buildTree(_ snaps: [ProcSnapshot]) -> [ProcNode]` — group by parent PID; root
  is launchd (PID 1). Orphans whose parent is missing attach to the root.
  Deterministic ordering (by PID, then name).
- `diff(old: Sample, new: Sample, interval: Double) -> DiffResult` — computes
  **CPU %** per PID from `(newCpuNs - oldCpuNs) / (interval * 1e9)` scaled to
  cores, and tags each PID `.new` / `.dying` / `.steady`. A PID present in `new`
  but not `old` is `.new`; present in `old` but not `new` is `.dying` (shown one
  refresh with a red flash, then dropped).

### 4. Model (`@Observable ProcessStore`)
- Holds the current `[ProcNode]` tree and per-node UI decoration (flash state,
  cpu %, resolved user name).
- Maintains a stable set of **expanded** node IDs and the **selected** PID, so a
  refresh does not collapse the tree or lose selection.
- Node identity is the PID (+ start time, to disambiguate PID reuse).

### 5. UI (SwiftUI)
- `List` with `OutlineGroup`/`DisclosureGroup` for the tree.
- Columns: PID, name, CPU %, memory (human-readable), user, status.
- **Color rules:** root-owned rows one tint, own-user another; `.new` → green
  flash decaying over ~1s, `.dying` → red flash. Tints are theme-aware
  (light/dark).
- Search field filters the flat set, then the tree is rebuilt from matches +
  their ancestors (so matched children stay reachable).
- Right-click context menu: **Terminate (SIGTERM)**, **Kill (SIGKILL)**, with a
  confirmation for kills of non-own-user or system processes.

### Kill path
- Determine ownership by comparing the target's uid to `getuid()`.
- **Own-user:** call `kill(pid, sig)` directly in-process.
- **Root / other-user:** send an XPC request to the helper.
- On `EPERM` from a direct kill, offer to retry via the helper.

### 6. ProcessManagerHelper (root LaunchDaemon via SMAppService)
- Registered with `SMAppService.daemon(plistName:)`; user approves once in
  System Settings → Login Items.
- Embedded in the app bundle: executable under
  `Contents/MacOS/`, launchd plist under `Contents/Library/LaunchDaemons/`.
- Exposes a single XPC method for Slice 1:
  `terminate(pid: pid_t, signal: Int32, reply: (Bool, Error?) -> Void)`.
- **Security:** the helper validates the connecting client's code-signing
  identity via the XPC connection's `auditToken` + a
  `SecCodeCheckValidity` requirement (same team/bundle id) before honoring any
  request, so arbitrary local processes cannot drive it.
- This XPC surface is the seam every future privileged feature extends.

### Prerequisite (setup step, not code)
Building/running the signed helper requires a valid signing identity — a
Developer ID (for distribution) or a self-signed cert (for local dev) — with
matching signatures between app and helper, and the app placed where launchd
will load its daemon. The implementation plan will include the signing +
approval steps.

## Data flow

```
timer tick
  → SamplerActor.sample()  (background, ProcBridge)
  → engine.buildTree + diff  (pure)
  → ProcessStore publishes  (@Observable, main actor)
  → SwiftUI re-renders tree + flashes
  → user right-clicks → Terminate/Kill
      → own-user: kill() in-process
      → else: XPC → helper terminate()
  → next tick reflects the change (node goes .dying, then drops)
```

## Error handling

| Condition | Behavior |
|---|---|
| Process exits mid-sample (`ESRCH`) | Skip silently; it will show as `.dying` next tick. |
| Restricted fields on other-user proc | Show name/PID from the listing; mark restricted fields "—". |
| Direct `kill` returns `EPERM` | Surface a non-fatal error; offer "retry as root (via helper)". |
| Helper not installed / not approved | Prompt to register via `SMAppService`; link to Login Items. |
| XPC connection invalidated | Reconnect once; if it fails, show actionable error. |
| Helper rejects client (bad signature) | Log + surface; never silently no-op. |

No error is swallowed silently — failures are surfaced to the user with the
next action to take.

## Testing (TDD)

- **Unit (pure engine):** `buildTree` with fixtures — normal tree, missing
  parent (orphan → root), PID reuse, empty input, single process. `diff` — new
  PID → `.new`, gone PID → `.dying`, CPU % from synthetic cpu-ns deltas
  (including 0% and multi-core >100%), interval edge cases.
- **Model:** expansion/selection state survives a refresh that adds/removes
  nodes; search rebuilds tree keeping ancestors of matches.
- **Integration:** spawn a `sleep 30` child, assert it appears in the tree under
  the app's PID, kill it via the own-user path, assert it disappears within two
  ticks. Repeat via a stubbed helper for the privileged path.
- ProcBridge is exercised only through `LibprocSource` in the integration test;
  unit tests use `FixtureSource`.

## Roadmap: later slices

Performance graphs, network/disk inspection, handle/dylib lookup, launchd
service management, run-as-user, stack traces — and the memory editor below.

### Planned (high priority): Memory Editor / Scanner

A Cheat-Engine-style attach-scan-edit workflow, treated as a headline future
slice, not an afterthought. Intended workflow:

1. **Attach** to a target process (acquire its Mach task port via
   `task_for_pid`, routed through the root helper).
2. **Enumerate regions** with `mach_vm_region` / `mach_vm_region_recurse` to map
   readable/writable memory.
3. **Scan** for a value the user knows (int8/16/32/64, float, double, string,
   byte pattern) across writable regions via `mach_vm_read_overwrite`, producing
   a candidate address list.
4. **Narrow** by rescanning: keep only addresses whose value changed / stayed /
   matches a new value (the iterative "next scan" that makes memory search
   practical).
5. **Edit** a resolved address with `mach_vm_write`, and optionally **freeze** it
   (a timer that keeps re-writing the value).
6. **Inspect** raw memory as a hex/value view around any address.

**Privilege reality for this slice:**
- `task_for_pid` on **own-user, non-hardened** processes works with the root
  helper, **SIP on**.
- Apple's own processes and **hardened-runtime** apps block `task_for_pid`
  regardless of root; editing *their* memory requires **SIP off** (+ Reduced
  Security). The UI must detect this and tell the user exactly why a target is
  unattachable and what flipping SIP would change — no silent failure.

The helper's XPC surface (established in Slice 1) is where the `task_for_pid`
brokering and read/write RPCs will live, which is why that seam is designed
generically now.
