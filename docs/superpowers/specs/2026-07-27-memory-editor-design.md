# ProcessManager — Design: Memory Editor / Scanner (Slice 2)

**Date:** 2026-07-27
**Status:** Approved (pending final spec review)
**Platform:** macOS 26.x, Apple Silicon (arm64)
**Builds on:** Slice 1 (live tree + kill). Reuses the setuid-root `pmhelper` seam.

## Vision

A Cheat-Engine-style memory scanner/editor built into ProcessManager: select a
process in the tree, open a sidebar, scan its memory for a value, narrow the
candidates by rescanning, then edit and optionally **freeze** an address. The
privileged work runs in the existing setuid-root `pmhelper`; the GUI stays
user-level.

## Scope

### In scope (Slice 2)
- **Attach** to the process currently selected in the process tree.
- Persistent, setuid-root memory backend: `pmhelper mem <pid>`.
- **Value types:** int8, int16, int32, int64 (signed), float, double, string
  (UTF-8/ASCII), raw bytes (hex). User-selectable.
- **First scan:** find **all** addresses in writable regions holding the value,
  and keep every match (the candidate set is never lossily truncated, so
  narrowing stays correct). The UI shows them through a virtualized/paged list —
  it never renders millions of rows, but the full set is retained for narrowing.
- **Optional "Limit result set" toggle (default OFF):** only to bound helper
  memory on a pathological first scan (e.g. scanning for `0`). When ON, the first
  scan stops collecting past a user-set cap and flags the set as capped, with a
  clear warning that a cap can drop the real address. Default keeps everything.
- **Next scan (narrowing):** exact, changed, unchanged, increased, decreased.
- **Write** a new value to a resolved address.
- **Freeze / unfreeze:** helper re-writes frozen addresses ~10×/sec.
- **Sidebar UI:** right-side, toggled by a toolbar button and ⌘M; closeable.
  Type picker, value field, First/Next scan, op picker, paged results table,
  per-address write + freeze toggle, live result count.
- **Honest SIP/attach failures:** when `task_for_pid` is refused (hardened /
  Apple-signed / platform binary), surface a clear "protected process — requires
  disabling SIP" message; never fail silently.

### Out of scope (later)
- Hex/raw memory viewer around an address.
- Pointer scanning / pointer maps, address lists saved to disk, data-structure
  dissection.
- Disassembly, breakpoints, code injection.
- Editing memory of hardened/Apple processes (needs SIP off; only the *messaging*
  about it is in scope).

## macOS reality (baked in)

- `task_for_pid` in the setuid-root helper works on the user's **own,
  non-hardened, non-platform** processes with SIP on. Most notarized apps ship
  hardened-runtime and will be **unattachable until SIP is disabled**. This slice
  works within SIP-on limits and reports clearly when a target is out of reach.
- Memory operations use Mach VM: `mach_vm_region_recurse`,
  `mach_vm_read_overwrite`, `mach_vm_write`, `mach_vm_protect` (to temporarily
  add write permission if a writable-looking region is write-protected).

## Architecture

```
┌───────────────────────────────────────────────────────────┐
│ Sidebar UI (SwiftUI)  — type/value/op, results, write, freeze │
├───────────────────────────────────────────────────────────┤
│ MemorySession (@MainActor @Observable) — attached pid, counts, │
│   current result page, frozen set; drives MemoryClient          │
├───────────────────────────────────────────────────────────┤
│ MemoryClient (Swift) — spawns & owns `pmhelper mem <pid>`,      │
│   sends commands, parses responses over stdin/stdout pipes      │
└───────────────────────────────────────────────────────────┘
              │ spawn (setuid-root), pipe protocol
              ▼
┌───────────────────────────────────────────────────────────┐
│ pmhelper (C) — `mem <pid>` persistent mode                     │
│   task_for_pid → scan engine (regions, typed compare, narrow)  │
│   candidate set in memory; read/write/freeze thread            │
└───────────────────────────────────────────────────────────┘
```

### 1. `pmhelper mem <pid>` (C, persistent, setuid-root)
- On start: `setuid(0)`, then `task_for_pid(mach_task_self(), pid, &task)`. If it
  fails, print a structured error line (`ERR attach <mach_error>`) and exit so
  the GUI can show the SIP message.
- Reads newline-delimited commands from **stdin**, writes responses to
  **stdout**. Runs a background **freeze thread**.
- Holds a **candidate set**: a growable array of `{ mach_vm_address_t addr;
  uint64_t last; }` (last raw value bits, for narrowing).

#### Commands (text protocol)
| Command | Response |
|---|---|
| `scan first <type> <value> [limit]` | `OK <count>` (all matches kept), or `OK <count> CAPPED` if the optional `limit` was hit |
| `scan next <type> <op> [value]` | `OK <count>` — narrows candidates in place |
| `results <offset> <limit>` | `RES <n>` then `n` lines `<hexaddr> <value>` |
| `write <hexaddr> <type> <value>` | `OK` or `ERR write <reason>` |
| `freeze <hexaddr> <type> <value>` | `OK` (freeze thread now maintains it) |
| `unfreeze <hexaddr>` | `OK` |
| `quit` | process exits |

- `<type>` ∈ `i8 i16 i32 i64 f32 f64 str bytes`. `<op>` ∈ `exact changed
  unchanged increased decreased`. For `str`/`bytes`, only `exact`/`changed`/
  `unchanged` are valid; numeric ops on them return `ERR op`.
- Result values are formatted per type; addresses are hex (`0x...`).

#### Scan engine
- **First scan:** walk regions via `mach_vm_region_recurse`, keep regions with
  `VM_PROT_WRITE` (or writable-via-`mach_vm_protect`). Read each region in
  chunks with `mach_vm_read_overwrite`; slide a window at the type's natural
  alignment comparing to the target; record matching addresses + their bits.
  **Every** match is kept — the candidate array grows as needed (~16 bytes per
  match: 8-byte address + 8-byte last value), so narrowing is always correct.
  Only if the caller passed the optional `limit` (the UI's "Limit result set"
  toggle) does it stop collecting past that count and append `CAPPED`. Default is
  unbounded; the UI pages the display via `results` and never renders the whole
  set.
- **Next scan:** for each candidate, re-read the current value at its address;
  apply the op against stored `last` (or the new `value` for `exact`); keep or
  drop; update `last`. O(candidates), fast.
- Pure comparison/narrowing helpers (`pm_match_exact`, `pm_match_delta`, typed
  read/format) are split out for unit testing without Mach.

### 2. `MemoryClient` (Swift)
- `init(pid:)` spawns `pmhelper mem <pid>` (resolved from the app bundle),
  wiring `Pipe`s to its stdin/stdout. Detects the immediate `ERR attach` line and
  throws `MemoryError.attachFailed(reason:)`.
- `async` methods: `firstScan(type:value:) -> Int`, `nextScan(type:op:value:) ->
  Int`, `results(offset:limit:) -> [ScanResult]`, `write(addr:type:value:)`,
  `freeze(...)`, `unfreeze(addr:)`, `detach()`.
- Serializes commands (one in flight); parses line responses. Reads run off the
  main thread.

### 3. `MemorySession` (`@MainActor @Observable`)
- State: `attachedPID`, `processName`, `valueType`, `resultCount`, `capped`,
  `limitEnabled`, `limit`, `resultPage: [ScanResult]`,
  `frozen: [Address: FrozenValue]`, `status` (idle/scanning/attached/error),
  `errorMessage`.
- Methods mirror the client and update state for the UI. Owns the `MemoryClient`.

### 4. Sidebar UI (SwiftUI)
- App gains a right sidebar via `HSplitView` / an overlay panel, width ~320,
  toggled by a toolbar button and the ⌘M key; closeable.
- Sections: **Attach** (selected process name/pid, Attach/Detach, error banner),
  **Scan** (type picker, value field, First Scan; op picker, Next Scan; a "Limit
  result set" toggle (default OFF) with an optional count; result count
  "1,234,567 → 42 → 3", `CAPPED` warning shown only when the toggle capped a
  scan), **Results** (virtualized/paged table: address · current value; page
  controls — never renders the full set at once), **Edit** (selected address:
  value field + Write; Freeze toggle), **Frozen** (list of frozen addresses with
  unfreeze).
- Attach uses the tree's selected PID from `ProcessStore.selected`.

## Data flow
```
select process in tree → click Attach (or ⌘M opens sidebar)
  → MemoryClient spawns `pmhelper mem <pid>` (setuid root)
  → task_for_pid ok?  no → show SIP/protected message
  → First Scan (type,value) → helper scans regions → OK <count>
  → Next Scan (op[,value]) → helper narrows candidates → OK <count>
  → results page → table shows addr+value
  → Write / Freeze → helper pokes / re-writes on its thread
  → Detach / close → `quit` → helper exits (freezes end)
```

## Error handling
| Condition | Behavior |
|---|---|
| `task_for_pid` denied | `MemoryError.attachFailed`; sidebar: "Protected process — requires disabling SIP." |
| Helper missing / not setuid | Prompt to run `./scripts/install.sh` (same as kill). |
| Very large first-scan match set | Kept in full (narrowing stays correct); UI shows the count and pages the display. Only if "Limit result set" is ON does it cap and warn ("capped — may miss the target; narrow the value"). |
| Write to unwritable region | `mach_vm_protect` to add write; if still fails, `ERR write` surfaced. |
| Target process exits while attached | Reads fail; helper emits `ERR gone`; session detaches with a notice. |
| Malformed protocol line | Client raises an error; never silently ignored. |

## Testing
- **C unit (pure):** typed read/compare/format and the narrowing predicates
  (`exact/changed/unchanged/increased/decreased`) against an in-process buffer
  with known values, all types.
- **C integration:** spawn a child that writes a known sentinel (e.g. an int and
  a float) into a heap buffer and loops; `mem` mode attaches, first-scans to find
  it, narrows, writes a new value, and the test confirms the child observes the
  change (via a shared file/pipe) — behind the setuid requirement, so it runs
  where permitted.
- **Swift:** `MemoryClient` parsing against a fake helper (a scripted process
  emitting canned protocol lines) — verifies command formatting and response
  parsing without root. `MemorySession` state transitions.
- **Manual:** attach to a non-hardened test app, scan/narrow/edit/freeze a value
  end to end; attach to a hardened app and confirm the SIP message appears.

## Deferred to later slices
Hex viewer, pointer scanning, saved address lists, data-structure dissection,
disassembly/breakpoints, hardened/Apple-process editing (SIP-off workflow).
