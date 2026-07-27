# ProcessManager — Slice 1 (Live Process Tree + Kill) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship a native macOS app that shows a live, color-coded process tree with per-process CPU/memory and can terminate any process (own-user directly, root/other-user via a signed root helper).

**Architecture:** All pure, testable logic (libproc C bridge, sampler, tree builder, diff/CPU% engine, observable store, kill routing) lives in a Swift Package `ProcessCore` tested via `swift test`. The SwiftUI app shell and the `SMAppService` root helper live in an Xcode project that links `ProcessCore`. Kill requests for own-user processes call `kill(2)` in-process; root/other-user requests go over XPC to the helper, which validates the caller's code signature before acting.

**Tech Stack:** Swift 6.3, SwiftUI, C (libproc via a module-map target), Swift Package Manager, Xcode 26.4, `SMAppService`, XPC, `SecCode`.

## Global Constraints

- Platform: macOS 26.x, Apple Silicon (arm64). SIP stays **ON** for this slice.
- Language: Swift 6.3 with strict concurrency; the C bridge is the only syscall-touching code.
- The pure engine (tree builder, diff) must contain **zero** syscalls so it is unit-testable with fixtures.
- App/helper bundle id prefix: `com.processmanager`. Helper bundle id: `com.processmanager.helper`.
- Node identity = `(pid, startTime)` to survive PID reuse across refreshes.
- No error is swallowed silently — every failure path surfaces to the user or a test assertion.
- Default sample interval: 1.0s.

---

## Prerequisite (do once, before Task 1)

- [ ] Point the toolchain at Xcode (the SDK is missing under CommandLineTools):

```bash
sudo xcode-select -s /Applications/Xcode.app
xcrun --show-sdk-version   # expect a 26.x version, no error
```

---

## Phase A — `ProcessCore` Swift Package (command-line testable)

### Task 1: Package scaffold + C bridge target

**Files:**
- Create: `ProcessCore/Package.swift`
- Create: `ProcessCore/Sources/CProcBridge/include/CProcBridge.h`
- Create: `ProcessCore/Sources/CProcBridge/include/module.modulemap`
- Create: `ProcessCore/Sources/CProcBridge/CProcBridge.c`
- Create: `ProcessCore/Sources/ProcessCore/Placeholder.swift` (empty target anchor, deleted in Task 2)
- Test: `ProcessCore/Tests/ProcessCoreTests/BridgeSmokeTests.swift`

**Interfaces:**
- Produces (C): `int pm_list_pids(pid_t *buf, int cap)` returns count (or -1); `int pm_proc_info(pid_t pid, pm_proc_t *out)` fills a flat struct, returns 0 on success / -1 on failure (`errno` set). `pm_proc_t` fields: `pid`, `ppid`, `uid`, `status`, `start_sec`, `start_usec`, `cpu_ns` (user+system), `resident_bytes`, `thread_count`, `char name[256]`, `char path[1024]`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
import CProcBridge

final class BridgeSmokeTests: XCTestCase {
    func testListPidsIncludesSelf() {
        var buf = [pid_t](repeating: 0, count: 4096)
        let n = pm_list_pids(&buf, Int32(buf.count))
        XCTAssertGreaterThan(n, 0)
        XCTAssertTrue(buf[0..<Int(n)].contains(getpid()))
    }

    func testProcInfoForSelf() {
        var info = pm_proc_t()
        XCTAssertEqual(pm_proc_info(getpid(), &info), 0)
        XCTAssertEqual(info.pid, getpid())
        XCTAssertGreaterThan(info.resident_bytes, 0)
        XCTAssertFalse(String(cString: withUnsafeBytes(of: info.name) { $0.baseAddress!.assumingMemoryBound(to: CChar.self) }).isEmpty)
    }
}
```

- [ ] **Step 2: Write `Package.swift`**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProcessCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ProcessCore", targets: ["ProcessCore"])],
    targets: [
        .target(name: "CProcBridge"),
        .target(name: "ProcessCore", dependencies: ["CProcBridge"]),
        .testTarget(name: "ProcessCoreTests", dependencies: ["ProcessCore", "CProcBridge"]),
    ]
)
```

- [ ] **Step 3: Write the C header `CProcBridge.h`**

```c
#ifndef CPROCBRIDGE_H
#define CPROCBRIDGE_H
#include <sys/types.h>
#include <stdint.h>

typedef struct {
    pid_t   pid;
    pid_t   ppid;
    uint32_t uid;
    uint32_t status;
    uint64_t start_sec;
    uint64_t start_usec;
    uint64_t cpu_ns;
    uint64_t resident_bytes;
    uint32_t thread_count;
    uint32_t task_info_ok;   /* 1 if cpu/memory/threads are valid; 0 if PROC_PIDTASKINFO was denied (e.g. EPERM on another user's process) */
    char    name[256];
    char    path[1024];
} pm_proc_t;

int pm_list_pids(pid_t *buf, int cap);
int pm_proc_info(pid_t pid, pm_proc_t *out);

#endif
```

- [ ] **Step 4: Write `module.modulemap`**

```
module CProcBridge {
    header "CProcBridge.h"
    export *
}
```

- [ ] **Step 5: Write `CProcBridge.c`**

```c
#include "CProcBridge.h"
#include <libproc.h>
#include <sys/proc_info.h>
#include <string.h>
#include <errno.h>

int pm_list_pids(pid_t *buf, int cap) {
    int bytes = proc_listpids(PROC_ALL_PIDS, 0, buf, cap * (int)sizeof(pid_t));
    if (bytes <= 0) return -1;
    return bytes / (int)sizeof(pid_t);
}

int pm_proc_info(pid_t pid, pm_proc_t *out) {
    struct proc_bsdinfo bsd;
    int r = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, PROC_PIDTBSDINFO_SIZE);
    if (r != PROC_PIDTBSDINFO_SIZE) return -1;

    memset(out, 0, sizeof(*out));
    out->pid = pid;
    out->ppid = bsd.pbi_ppid;
    out->uid = bsd.pbi_uid;
    out->status = bsd.pbi_status;
    out->start_sec = bsd.pbi_start_tvsec;
    out->start_usec = bsd.pbi_start_tvusec;
    strncpy(out->name, bsd.pbi_name[0] ? bsd.pbi_name : bsd.pbi_comm, sizeof(out->name) - 1);

    struct proc_taskinfo task;
    if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, PROC_PIDTASKINFO_SIZE) == PROC_PIDTASKINFO_SIZE) {
        out->cpu_ns = task.pti_total_user + task.pti_total_system;
        out->resident_bytes = task.pti_resident_size;
        out->thread_count = task.pti_threadnum;
        out->task_info_ok = 1;
    } else {
        out->task_info_ok = 0; /* another user's process, or it exited: stats unavailable */
    }

    char pathbuf[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, pathbuf, sizeof(pathbuf)) > 0) {
        strncpy(out->path, pathbuf, sizeof(out->path) - 1);
    }
    return 0;
}
```

- [ ] **Step 6: Add a one-line placeholder so the ProcessCore target compiles**

`ProcessCore/Sources/ProcessCore/Placeholder.swift`:
```swift
// Removed in Task 2.
enum ProcessCorePlaceholder {}
```

- [ ] **Step 7: Run tests to verify they pass**

Run: `cd ProcessCore && swift test --filter BridgeSmokeTests`
Expected: 2 tests PASS (they exercise the real current process).

- [ ] **Step 8: Commit**

```bash
git add ProcessCore
git commit -m "feat: ProcessCore package + libproc C bridge"
```

---

### Task 2: `ProcSnapshot` model + `ProcessSource` protocol + fixtures

**Files:**
- Create: `ProcessCore/Sources/ProcessCore/ProcSnapshot.swift`
- Create: `ProcessCore/Sources/ProcessCore/ProcessSource.swift`
- Delete: `ProcessCore/Sources/ProcessCore/Placeholder.swift`
- Test: `ProcessCore/Tests/ProcessCoreTests/FixtureSourceTests.swift`

**Interfaces:**
- Produces: `struct ProcSnapshot: Sendable, Equatable { let pid: Int32; let ppid: Int32; let uid: UInt32; let name: String; let path: String; let cpuNanos: UInt64; let residentBytes: UInt64; let threadCount: UInt32; let status: UInt32; let startTime: TimeInterval; let taskInfoValid: Bool }` (`taskInfoValid` defaults to `true` in the initializer so fixtures need not pass it)
- Produces: `struct ProcID: Hashable, Sendable { let pid: Int32; let startTime: TimeInterval }` and `var ProcSnapshot.id: ProcID`
- Produces: `protocol ProcessSource: Sendable { func sample() throws -> [ProcSnapshot] }`
- Produces: `struct FixtureSource: ProcessSource { var snapshots: [ProcSnapshot]; func sample() -> [ProcSnapshot] }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import ProcessCore

final class FixtureSourceTests: XCTestCase {
    func testFixtureSourceReturnsGivenSnapshots() throws {
        let s = ProcSnapshot(pid: 42, ppid: 1, uid: 501, name: "test",
                             path: "/bin/test", cpuNanos: 100, residentBytes: 2048,
                             threadCount: 1, status: 2, startTime: 1000)
        let src = FixtureSource(snapshots: [s])
        let out = try src.sample()
        XCTAssertEqual(out, [s])
        XCTAssertEqual(s.id, ProcID(pid: 42, startTime: 1000))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ProcessCore && swift test --filter FixtureSourceTests`
Expected: FAIL — `ProcSnapshot` / `FixtureSource` undefined.

- [ ] **Step 3: Write `ProcSnapshot.swift`**

```swift
import Foundation

public struct ProcID: Hashable, Sendable {
    public let pid: Int32
    public let startTime: TimeInterval
    public init(pid: Int32, startTime: TimeInterval) { self.pid = pid; self.startTime = startTime }
}

public struct ProcSnapshot: Sendable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let name: String
    public let path: String
    public let cpuNanos: UInt64
    public let residentBytes: UInt64
    public let threadCount: UInt32
    public let status: UInt32
    public let startTime: TimeInterval
    public let taskInfoValid: Bool

    public init(pid: Int32, ppid: Int32, uid: UInt32, name: String, path: String,
                cpuNanos: UInt64, residentBytes: UInt64, threadCount: UInt32,
                status: UInt32, startTime: TimeInterval, taskInfoValid: Bool = true) {
        self.pid = pid; self.ppid = ppid; self.uid = uid; self.name = name
        self.path = path; self.cpuNanos = cpuNanos; self.residentBytes = residentBytes
        self.threadCount = threadCount; self.status = status; self.startTime = startTime
        self.taskInfoValid = taskInfoValid
    }

    public var id: ProcID { ProcID(pid: pid, startTime: startTime) }
}
```

- [ ] **Step 4: Write `ProcessSource.swift`**

```swift
public protocol ProcessSource: Sendable {
    func sample() throws -> [ProcSnapshot]
}

public struct FixtureSource: ProcessSource {
    public var snapshots: [ProcSnapshot]
    public init(snapshots: [ProcSnapshot]) { self.snapshots = snapshots }
    public func sample() throws -> [ProcSnapshot] { snapshots }
}
```

- [ ] **Step 5: Delete the placeholder**

```bash
rm ProcessCore/Sources/ProcessCore/Placeholder.swift
```

- [ ] **Step 6: Run test to verify it passes**

Run: `cd ProcessCore && swift test --filter FixtureSourceTests`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add -A && git commit -m "feat: ProcSnapshot model + ProcessSource protocol + fixtures"
```

---

### Task 3: `LibprocSource` (real sampling) + integration test

**Files:**
- Create: `ProcessCore/Sources/ProcessCore/LibprocSource.swift`
- Test: `ProcessCore/Tests/ProcessCoreTests/LibprocSourceTests.swift`

**Interfaces:**
- Consumes: `ProcessSource`, `ProcSnapshot`, `CProcBridge` (`pm_list_pids`, `pm_proc_info`, `pm_proc_t`).
- Produces: `struct LibprocSource: ProcessSource { init(); func sample() throws -> [ProcSnapshot] }` — skips PIDs whose `pm_proc_info` returns -1 (they exited mid-scan).

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import ProcessCore

final class LibprocSourceTests: XCTestCase {
    func testSampleIncludesCurrentProcess() throws {
        let out = try LibprocSource().sample()
        let me = out.first { $0.pid == getpid() }
        XCTAssertNotNil(me)
        XCTAssertGreaterThan(me!.residentBytes, 0)
        XCTAssertFalse(me!.name.isEmpty)
    }
    func testSampleSkipsVanishedPidsGracefully() throws {
        // Just assert it does not throw and returns a plausible count.
        let out = try LibprocSource().sample()
        XCTAssertGreaterThan(out.count, 5)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ProcessCore && swift test --filter LibprocSourceTests`
Expected: FAIL — `LibprocSource` undefined.

- [ ] **Step 3: Write `LibprocSource.swift`**

```swift
import Foundation
import CProcBridge

public struct LibprocSource: ProcessSource {
    public init() {}

    public func sample() throws -> [ProcSnapshot] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = pm_list_pids(&pids, Int32(pids.count))
        guard n > 0 else { return [] }

        var result: [ProcSnapshot] = []
        result.reserveCapacity(Int(n))
        for i in 0..<Int(n) {
            let pid = pids[i]
            if pid == 0 { continue }
            var info = pm_proc_t()
            guard pm_proc_info(pid, &info) == 0 else { continue } // exited mid-scan
            let name = withUnsafeBytes(of: info.name) { raw -> String in
                String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            let path = withUnsafeBytes(of: info.path) { raw -> String in
                String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            let start = TimeInterval(info.start_sec) + TimeInterval(info.start_usec) / 1_000_000
            result.append(ProcSnapshot(
                pid: info.pid, ppid: info.ppid, uid: info.uid, name: name, path: path,
                cpuNanos: info.cpu_ns, residentBytes: info.resident_bytes,
                threadCount: info.thread_count, status: info.status, startTime: start,
                taskInfoValid: info.task_info_ok == 1))
        }
        return result
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ProcessCore && swift test --filter LibprocSourceTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: LibprocSource real process sampling"
```

---

### Task 4: Tree builder (pure)

**Files:**
- Create: `ProcessCore/Sources/ProcessCore/ProcNode.swift`
- Create: `ProcessCore/Sources/ProcessCore/TreeBuilder.swift`
- Test: `ProcessCore/Tests/ProcessCoreTests/TreeBuilderTests.swift`

**Interfaces:**
- Produces: `struct ProcNode: Sendable, Identifiable { let snapshot: ProcSnapshot; var children: [ProcNode]; var id: ProcID { snapshot.id } }`
- Produces: `func buildTree(_ snaps: [ProcSnapshot]) -> [ProcNode]` — groups by `ppid`; PID 1 (launchd) and any snapshot whose `ppid` is not present become roots; children sorted by `(pid, name)`; roots sorted the same way. No syscalls.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import ProcessCore

private func snap(_ pid: Int32, _ ppid: Int32, _ name: String = "p") -> ProcSnapshot {
    ProcSnapshot(pid: pid, ppid: ppid, uid: 0, name: name, path: "", cpuNanos: 0,
                 residentBytes: 0, threadCount: 1, status: 2, startTime: 0)
}

final class TreeBuilderTests: XCTestCase {
    func testEmptyInput() { XCTAssertTrue(buildTree([]).isEmpty) }

    func testSimpleParentChild() {
        let tree = buildTree([snap(1, 0), snap(10, 1), snap(11, 1)])
        XCTAssertEqual(tree.map(\.snapshot.pid), [1])
        XCTAssertEqual(tree[0].children.map(\.snapshot.pid), [10, 11])
    }

    func testOrphanAttachesToRootLevel() {
        // parent 999 is absent -> pid 50 becomes a root.
        let tree = buildTree([snap(1, 0), snap(50, 999)])
        XCTAssertEqual(Set(tree.map(\.snapshot.pid)), Set([1, 50]))
    }

    func testChildrenSortedByPid() {
        let tree = buildTree([snap(1, 0), snap(30, 1), snap(20, 1)])
        XCTAssertEqual(tree[0].children.map(\.snapshot.pid), [20, 30])
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ProcessCore && swift test --filter TreeBuilderTests`
Expected: FAIL — `buildTree` / `ProcNode` undefined.

- [ ] **Step 3: Write `ProcNode.swift`**

```swift
public struct ProcNode: Sendable, Identifiable {
    public var snapshot: ProcSnapshot
    public var children: [ProcNode]
    public var id: ProcID { snapshot.id }
    public init(snapshot: ProcSnapshot, children: [ProcNode] = []) {
        self.snapshot = snapshot; self.children = children
    }
}
```

- [ ] **Step 4: Write `TreeBuilder.swift`**

```swift
public func buildTree(_ snaps: [ProcSnapshot]) -> [ProcNode] {
    let present = Set(snaps.map(\.pid))
    var childrenByPid: [Int32: [ProcSnapshot]] = [:]
    var roots: [ProcSnapshot] = []
    for s in snaps {
        if s.ppid == 0 || s.pid == 1 || !present.contains(s.ppid) {
            roots.append(s)
        } else {
            childrenByPid[s.ppid, default: []].append(s)
        }
    }
    func node(_ s: ProcSnapshot) -> ProcNode {
        let kids = (childrenByPid[s.pid] ?? [])
            .sorted { ($0.pid, $0.name) < ($1.pid, $1.name) }
            .map(node)
        return ProcNode(snapshot: s, children: kids)
    }
    return roots.sorted { ($0.pid, $0.name) < ($1.pid, $1.name) }.map(node)
}
```

- [ ] **Step 5: Run test to verify it passes**

Run: `cd ProcessCore && swift test --filter TreeBuilderTests`
Expected: 4 tests PASS.

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat: pure process tree builder"
```

---

### Task 5: Diff + CPU% engine (pure)

**Files:**
- Create: `ProcessCore/Sources/ProcessCore/DiffEngine.swift`
- Test: `ProcessCore/Tests/ProcessCoreTests/DiffEngineTests.swift`

**Interfaces:**
- Produces: `enum ProcState: Sendable { case new, steady, dying }`
- Produces: `struct DiffEntry: Sendable { let id: ProcID; let cpuPercent: Double; let state: ProcState }`
- Produces: `func diff(old: [ProcSnapshot], new: [ProcSnapshot], interval: TimeInterval) -> [ProcID: DiffEntry]` — a PID in `new` only → `.new` (cpu 0); in both → `.steady`, cpu `= (newCpu-oldCpu)/(interval*1e9)*100`; in `old` only → `.dying` (cpu 0). `interval <= 0` yields cpu 0.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import ProcessCore

private func s(_ pid: Int32, cpu: UInt64) -> ProcSnapshot {
    ProcSnapshot(pid: pid, ppid: 1, uid: 0, name: "p", path: "", cpuNanos: cpu,
                 residentBytes: 0, threadCount: 1, status: 2, startTime: 0)
}

final class DiffEngineTests: XCTestCase {
    func testNewProcess() {
        let d = diff(old: [], new: [s(10, cpu: 0)], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]?.state, .new)
    }
    func testDyingProcess() {
        let d = diff(old: [s(10, cpu: 0)], new: [], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]?.state, .dying)
    }
    func testCpuPercentFullCore() {
        // 1e9 ns of cpu over 1s == 100%.
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 1_000_000_000)], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 100, accuracy: 0.01)
    }
    func testCpuMultiCoreOver100() {
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 2_000_000_000)], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 200, accuracy: 0.01)
    }
    func testZeroIntervalGivesZeroCpu() {
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 5)], interval: 0)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 0)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ProcessCore && swift test --filter DiffEngineTests`
Expected: FAIL — `diff` undefined.

- [ ] **Step 3: Write `DiffEngine.swift`**

```swift
import Foundation

public enum ProcState: Sendable { case new, steady, dying }

public struct DiffEntry: Sendable {
    public let id: ProcID
    public let cpuPercent: Double
    public let state: ProcState
}

public func diff(old: [ProcSnapshot], new: [ProcSnapshot], interval: TimeInterval) -> [ProcID: DiffEntry] {
    let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
    let newByID = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) })
    var out: [ProcID: DiffEntry] = [:]

    for (id, n) in newByID {
        if let o = oldByID[id] {
            var cpu = 0.0
            if interval > 0, n.cpuNanos >= o.cpuNanos {
                cpu = Double(n.cpuNanos - o.cpuNanos) / (interval * 1_000_000_000) * 100
            }
            out[id] = DiffEntry(id: id, cpuPercent: cpu, state: .steady)
        } else {
            out[id] = DiffEntry(id: id, cpuPercent: 0, state: .new)
        }
    }
    for (id, _) in oldByID where newByID[id] == nil {
        out[id] = DiffEntry(id: id, cpuPercent: 0, state: .dying)
    }
    return out
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ProcessCore && swift test --filter DiffEngineTests`
Expected: 5 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: diff + CPU% engine"
```

---

### Task 6: `ProcessStore` (@Observable model)

**Files:**
- Create: `ProcessCore/Sources/ProcessCore/ProcessStore.swift`
- Test: `ProcessCore/Tests/ProcessCoreTests/ProcessStoreTests.swift`

**Interfaces:**
- Consumes: `ProcSnapshot`, `ProcNode`, `buildTree`, `diff`, `ProcState`, `ProcID`.
- Produces: `@MainActor @Observable final class ProcessStore` with:
  - `private(set) var tree: [ProcNode]`
  - `private(set) var diffByID: [ProcID: DiffEntry]`
  - `var expanded: Set<ProcID>` (owned by UI, persists across refreshes)
  - `var selected: ProcID?`
  - `func apply(previous: [ProcSnapshot]?, current: [ProcSnapshot], interval: TimeInterval)` — rebuilds `tree` from `current`, sets `diffByID`; leaves `expanded`/`selected` untouched.
  - `func cpuPercent(for id: ProcID) -> Double`
  - `func state(for id: ProcID) -> ProcState`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import ProcessCore

@MainActor
final class ProcessStoreTests: XCTestCase {
    private func s(_ pid: Int32, _ ppid: Int32, cpu: UInt64 = 0) -> ProcSnapshot {
        ProcSnapshot(pid: pid, ppid: ppid, uid: 0, name: "p", path: "", cpuNanos: cpu,
                     residentBytes: 0, threadCount: 1, status: 2, startTime: 0)
    }

    func testApplyBuildsTreeAndPreservesExpansion() {
        let store = ProcessStore()
        store.expanded = [ProcID(pid: 1, startTime: 0)]
        store.selected = ProcID(pid: 10, startTime: 0)
        store.apply(previous: nil, current: [s(1, 0), s(10, 1)], interval: 1)

        XCTAssertEqual(store.tree.map(\.snapshot.pid), [1])
        XCTAssertEqual(store.tree[0].children.map(\.snapshot.pid), [10])
        // A refresh that adds a node keeps expansion + selection.
        store.apply(previous: [s(1, 0), s(10, 1)],
                    current: [s(1, 0), s(10, 1), s(11, 1)], interval: 1)
        XCTAssertEqual(store.expanded, [ProcID(pid: 1, startTime: 0)])
        XCTAssertEqual(store.selected, ProcID(pid: 10, startTime: 0))
        XCTAssertEqual(store.state(for: ProcID(pid: 11, startTime: 0)), .new)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ProcessCore && swift test --filter ProcessStoreTests`
Expected: FAIL — `ProcessStore` undefined.

- [ ] **Step 3: Write `ProcessStore.swift`**

```swift
import Foundation
import Observation

@MainActor
@Observable
public final class ProcessStore {
    public private(set) var tree: [ProcNode] = []
    public private(set) var diffByID: [ProcID: DiffEntry] = [:]
    public var expanded: Set<ProcID> = []
    public var selected: ProcID?

    public init() {}

    public func apply(previous: [ProcSnapshot]?, current: [ProcSnapshot], interval: TimeInterval) {
        tree = buildTree(current)
        diffByID = diff(old: previous ?? [], new: current, interval: interval)
    }

    public func cpuPercent(for id: ProcID) -> Double { diffByID[id]?.cpuPercent ?? 0 }
    public func state(for id: ProcID) -> ProcState { diffByID[id]?.state ?? .steady }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ProcessCore && swift test --filter ProcessStoreTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: ProcessStore observable model"
```

---

### Task 7: Kill routing (own-user direct path)

**Files:**
- Create: `ProcessCore/Sources/ProcessCore/Killer.swift`
- Test: `ProcessCore/Tests/ProcessCoreTests/KillerTests.swift`

**Interfaces:**
- Produces: `enum KillSignal: Int32, Sendable { case term = 15; case kill = 9 }`
- Produces: `enum KillError: Error, Equatable { case permissionDenied; case noSuchProcess; case failed(Int32) }`
- Produces: `protocol Killer: Sendable { func terminate(pid: Int32, signal: KillSignal) async throws }`
- Produces: `struct DirectKiller: Killer` — wraps `kill(2)`; maps `EPERM` → `.permissionDenied`, `ESRCH` → `.noSuchProcess`, else `.failed(errno)`.
- Produces: `func isOwnUser(_ uid: UInt32) -> Bool` (`uid == getuid()`).

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
import Foundation
@testable import ProcessCore

final class KillerTests: XCTestCase {
    func testTerminatesSpawnedChild() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let pid = p.processIdentifier

        try await DirectKiller().terminate(pid: pid, signal: .kill)
        p.waitUntilExit()
        XCTAssertFalse(p.isRunning)
    }

    func testNoSuchProcess() async {
        do {
            try await DirectKiller().terminate(pid: 999_999, signal: .term)
            XCTFail("expected error")
        } catch let e as KillError {
            XCTAssertEqual(e, .noSuchProcess)
        } catch { XCTFail("wrong error \(error)") }
    }

    func testIsOwnUser() {
        XCTAssertTrue(isOwnUser(getuid()))
        XCTAssertFalse(isOwnUser(getuid() &+ 1))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ProcessCore && swift test --filter KillerTests`
Expected: FAIL — `DirectKiller` undefined.

- [ ] **Step 3: Write `Killer.swift`**

```swift
import Foundation

public enum KillSignal: Int32, Sendable { case term = 15, kill = 9 }

public enum KillError: Error, Equatable {
    case permissionDenied, noSuchProcess, failed(Int32)
}

public protocol Killer: Sendable {
    func terminate(pid: Int32, signal: KillSignal) async throws
}

public struct DirectKiller: Killer {
    public init() {}
    public func terminate(pid: Int32, signal: KillSignal) async throws {
        if kill(pid, signal.rawValue) == 0 { return }
        switch errno {
        case EPERM: throw KillError.permissionDenied
        case ESRCH: throw KillError.noSuchProcess
        default:    throw KillError.failed(errno)
        }
    }
}

public func isOwnUser(_ uid: UInt32) -> Bool { uid == getuid() }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ProcessCore && swift test --filter KillerTests`
Expected: 3 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: kill routing with direct (own-user) path"
```

---

## Phase B — Xcode app shell

> These tasks require Xcode (GUI) for target creation, entitlements, and signing.
> Build/verify each with:
> `xcodebuild -project ProcessManager.xcodeproj -scheme ProcessManager -destination 'platform=macOS' build`

### Task 8: Xcode project + link `ProcessCore` + launch a window

**Files:**
- Create: `ProcessManager.xcodeproj` (Xcode: macOS App, SwiftUI, name `ProcessManager`, bundle id `com.processmanager.app`)
- Create: `ProcessManager/ProcessManagerApp.swift`
- Modify: project settings — add local Swift Package dependency on `../ProcessCore`, link product `ProcessCore`.

**Interfaces:**
- Consumes: `ProcessCore` (imported).
- Produces: a running windowed app titled "ProcessManager".

- [ ] **Step 1: Create the app target in Xcode**

New Project → macOS → App → Product Name `ProcessManager`, Interface SwiftUI, Language Swift. Save into the repo root (alongside `ProcessCore/`).

- [ ] **Step 2: Add `ProcessCore` as a local package**

File → Add Package Dependencies → Add Local → select `ProcessCore/`. Add `ProcessCore` library to the `ProcessManager` target's Frameworks.

- [ ] **Step 3: Replace `ProcessManagerApp.swift`**

```swift
import SwiftUI
import ProcessCore

@main
struct ProcessManagerApp: App {
    var body: some Scene {
        WindowGroup("ProcessManager") {
            ContentView()
                .frame(minWidth: 720, minHeight: 480)
        }
    }
}

struct ContentView: View {
    var body: some View { Text("ProcessManager").padding() }
}
```

- [ ] **Step 4: Build and run**

Run: `xcodebuild -project ProcessManager.xcodeproj -scheme ProcessManager -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED. Launching shows an empty window titled ProcessManager.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: Xcode app shell linking ProcessCore"
```

---

### Task 9: Sampler loop + live tree view with columns and color rules

**Files:**
- Create: `ProcessManager/SamplerLoop.swift`
- Create: `ProcessManager/ProcessTreeView.swift`
- Modify: `ProcessManager/ProcessManagerApp.swift` (host the tree view + start the loop)

**Interfaces:**
- Consumes: `ProcessStore`, `LibprocSource`, `ProcNode`, `ProcState`, `ProcID`.
- Produces: `@MainActor final class SamplerLoop` with `init(store: ProcessStore, source: ProcessSource, interval: TimeInterval = 1.0)`, `func start()`, `func stop()`. `ProcessTreeView(store:)`.

- [ ] **Step 1: Write `SamplerLoop.swift`**

```swift
import Foundation
import ProcessCore

@MainActor
final class SamplerLoop {
    private let store: ProcessStore
    private let source: ProcessSource
    private let interval: TimeInterval
    private var task: Task<Void, Never>?
    private var previous: [ProcSnapshot]?

    init(store: ProcessStore, source: ProcessSource, interval: TimeInterval = 1.0) {
        self.store = store; self.source = source; self.interval = interval
    }

    func start() {
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let src = self.source
                let current = try? await Task.detached { try src.sample() }.value
                if let current {
                    self.store.apply(previous: self.previous, current: current, interval: self.interval)
                    self.previous = current
                }
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }
    func stop() { task?.cancel(); task = nil }
}
```

- [ ] **Step 2: Write `ProcessTreeView.swift`**

```swift
import SwiftUI
import ProcessCore

struct ProcessTreeView: View {
    let store: ProcessStore

    var body: some View {
        List(store.tree, children: \.childrenOrNil, selection: Binding(
            get: { store.selected }, set: { store.selected = $0 })) { node in
            ProcessRow(node: node,
                       cpu: store.cpuPercent(for: node.id),
                       state: store.state(for: node.id))
        }
    }
}

private extension ProcNode {
    // List(children:) needs nil (not empty) to hide the disclosure triangle.
    var childrenOrNil: [ProcNode]? { children.isEmpty ? nil : children }
}

struct ProcessRow: View {
    let node: ProcNode
    let cpu: Double
    let state: ProcState

    var body: some View {
        HStack {
            Text("\(node.snapshot.pid)").frame(width: 64, alignment: .trailing)
                .foregroundStyle(.secondary)
            Text(node.snapshot.name).frame(maxWidth: .infinity, alignment: .leading)
            Text(node.snapshot.taskInfoValid ? String(format: "%.1f%%", cpu) : "—")
                .frame(width: 64, alignment: .trailing)
            Text(node.snapshot.taskInfoValid ? memoryString(node.snapshot.residentBytes) : "—")
                .frame(width: 90, alignment: .trailing)
            Text(node.snapshot.uid == 0 ? "root" : "\(node.snapshot.uid)")
                .frame(width: 60, alignment: .leading).foregroundStyle(.secondary)
        }
        .font(.system(.body, design: .monospaced))
        .listRowBackground(rowColor)
    }

    private var rowColor: Color? {
        switch state {
        case .new:    return Color.green.opacity(0.25)
        case .dying:  return Color.red.opacity(0.25)
        case .steady: return node.snapshot.uid == 0 ? Color.orange.opacity(0.08) : nil
        }
    }

    private func memoryString(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}
```

- [ ] **Step 3: Wire it into the app**

Replace `ContentView` in `ProcessManagerApp.swift`:
```swift
struct ContentView: View {
    @State private var store = ProcessStore()
    @State private var loop: SamplerLoop?
    var body: some View {
        ProcessTreeView(store: store)
            .onAppear {
                let l = SamplerLoop(store: store, source: LibprocSource())
                l.start(); loop = l
            }
            .onDisappear { loop?.stop() }
    }
}
```

- [ ] **Step 4: Build and run**

Run: `xcodebuild -project ProcessManager.xcodeproj -scheme ProcessManager -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED; launching shows a live-updating process tree with PID/name/CPU%/memory/user columns, root rows tinted, new processes flashing green.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: live sampler loop + process tree UI with color rules"
```

---

### Task 10: Search / filter

**Files:**
- Modify: `ProcessManager/ProcessTreeView.swift`
- Create: `ProcessManager/FilterTree.swift`
- Test: `ProcessCore/Tests/ProcessCoreTests/FilterTreeTests.swift` (logic lives in ProcessCore)
- Create: `ProcessCore/Sources/ProcessCore/FilterTree.swift`

**Interfaces:**
- Produces: `func filterTree(_ nodes: [ProcNode], query: String) -> [ProcNode]` in ProcessCore — case-insensitive match on name or PID; a node is kept if it matches OR any descendant matches (ancestors of matches are retained). Empty query returns input unchanged.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import ProcessCore

final class FilterTreeTests: XCTestCase {
    private func node(_ pid: Int32, _ name: String, _ kids: [ProcNode] = []) -> ProcNode {
        ProcNode(snapshot: ProcSnapshot(pid: pid, ppid: 1, uid: 0, name: name, path: "",
            cpuNanos: 0, residentBytes: 0, threadCount: 1, status: 2, startTime: 0), children: kids)
    }
    func testEmptyQueryReturnsAll() {
        let t = [node(1, "launchd", [node(2, "bash")])]
        XCTAssertEqual(filterTree(t, query: "").count, 1)
    }
    func testKeepsAncestorOfMatch() {
        let t = [node(1, "launchd", [node(2, "safari")])]
        let f = filterTree(t, query: "safari")
        XCTAssertEqual(f.map(\.snapshot.pid), [1])
        XCTAssertEqual(f[0].children.map(\.snapshot.pid), [2])
    }
    func testMatchByPid() {
        let t = [node(1, "launchd", [node(4242, "x")])]
        XCTAssertEqual(filterTree(t, query: "4242")[0].children.map(\.snapshot.pid), [4242])
    }
    func testNoMatchDropsBranch() {
        let t = [node(1, "launchd", [node(2, "bash")]), node(9, "zzz")]
        XCTAssertEqual(filterTree(t, query: "bash").map(\.snapshot.pid), [1])
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ProcessCore && swift test --filter FilterTreeTests`
Expected: FAIL — `filterTree` undefined.

- [ ] **Step 3: Write `ProcessCore/Sources/ProcessCore/FilterTree.swift`**

```swift
public func filterTree(_ nodes: [ProcNode], query: String) -> [ProcNode] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    if q.isEmpty { return nodes }
    func keep(_ node: ProcNode) -> ProcNode? {
        let selfMatch = node.snapshot.name.lowercased().contains(q)
            || String(node.snapshot.pid).contains(q)
        let keptKids = node.children.compactMap(keep)
        if selfMatch || !keptKids.isEmpty {
            return ProcNode(snapshot: node.snapshot, children: keptKids)
        }
        return nil
    }
    return nodes.compactMap(keep)
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ProcessCore && swift test --filter FilterTreeTests`
Expected: 4 tests PASS.

- [ ] **Step 5: Add the search field in the UI**

In `ProcessTreeView`, add `@State private var query = ""`, wrap the `List` in a `VStack` with a `TextField("Search", text: $query)` styled `.roundedBorder`, and change the `List` data source to `filterTree(store.tree, query: query)`.

- [ ] **Step 6: Build and commit**

Run: `xcodebuild -project ProcessManager.xcodeproj -scheme ProcessManager -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED; typing filters the tree while keeping matched processes' ancestors visible.

```bash
git add -A && git commit -m "feat: process tree search/filter"
```

---

### Task 11: Context menu → terminate own-user process end-to-end

**Files:**
- Modify: `ProcessManager/ProcessTreeView.swift`
- Create: `ProcessManager/KillCoordinator.swift`

**Interfaces:**
- Consumes: `Killer`, `DirectKiller`, `KillSignal`, `KillError`, `isOwnUser`.
- Produces: `@MainActor final class KillCoordinator` with `var lastError: String?` and `func kill(_ snapshot: ProcSnapshot, signal: KillSignal) async`. For Slice 1 Phase B it uses `DirectKiller`; Task 15 swaps in helper routing.

- [ ] **Step 1: Write `KillCoordinator.swift`**

```swift
import Foundation
import ProcessCore

@MainActor
final class KillCoordinator {
    var lastError: String?
    private let direct: Killer = DirectKiller()

    func kill(_ snapshot: ProcSnapshot, signal: KillSignal) async {
        do {
            try await direct.terminate(pid: snapshot.pid, signal: signal)
            lastError = nil
        } catch KillError.permissionDenied {
            lastError = "Permission denied killing \(snapshot.name) (\(snapshot.pid)). A root helper is required (Task 15)."
        } catch KillError.noSuchProcess {
            lastError = nil // already gone
        } catch {
            lastError = "Failed to kill \(snapshot.name): \(error)"
        }
    }
}
```

- [ ] **Step 2: Add the context menu**

In `ProcessRow`, take a `let coordinator: KillCoordinator` and add:
```swift
.contextMenu {
    Button("Terminate (SIGTERM)") { Task { await coordinator.kill(node.snapshot, signal: .term) } }
    Button("Kill (SIGKILL)", role: .destructive) { Task { await coordinator.kill(node.snapshot, signal: .kill) } }
}
```
Thread a shared `@State private var coordinator = KillCoordinator()` from `ContentView` down to each row, and present `coordinator.lastError` via an `.alert`.

- [ ] **Step 3: Manual verification**

Run the app. In another terminal: `sleep 300 &`. Find it in the tree, right-click → Kill (SIGKILL). Confirm it disappears within ~2 refreshes and `sleep` reports Killed.
Expected: own-user process dies; no error alert.

- [ ] **Step 4: Build and commit**

Run: `xcodebuild -project ProcessManager.xcodeproj -scheme ProcessManager -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

```bash
git add -A && git commit -m "feat: context-menu terminate/kill for own-user processes"
```

---

## Phase C — Root helper + full kill (any process)

### Task 12: XPC protocol + helper executable

**Files:**
- Create: `ProcessManagerHelper/` target (Xcode: macOS Command Line Tool, product name `com.processmanager.helper`)
- Create: `Shared/HelperProtocol.swift` (added to both app and helper targets)
- Create: `ProcessManagerHelper/main.swift`
- Create: `ProcessManagerHelper/HelperService.swift`

**Interfaces:**
- Produces: `@objc protocol HelperProtocol { func terminate(pid: Int32, signal: Int32, reply: @escaping (Bool, String?) -> Void) }`
- Produces: a Mach-service XPC listener named `com.processmanager.helper`.

- [ ] **Step 1: Create the helper target**

Xcode → File → New → Target → macOS → Command Line Tool, name `com.processmanager.helper`. Set its bundle id to `com.processmanager.helper`.

- [ ] **Step 2: Write `Shared/HelperProtocol.swift` (membership: app + helper)**

```swift
import Foundation

@objc public protocol HelperProtocol {
    func terminate(pid: Int32, signal: Int32, reply: @escaping (Bool, String?) -> Void)
}

public let helperMachServiceName = "com.processmanager.helper"
```

- [ ] **Step 3: Write `HelperService.swift`**

```swift
import Foundation

final class HelperService: NSObject, HelperProtocol, NSXPCListenerDelegate {
    func terminate(pid: Int32, signal: Int32, reply: @escaping (Bool, String?) -> Void) {
        if kill(pid, signal) == 0 { reply(true, nil); return }
        reply(false, String(cString: strerror(errno)))
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        // Signature validation added in Task 13.
        c.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        c.exportedObject = self
        c.resume()
        return true
    }
}
```

- [ ] **Step 4: Write `main.swift`**

```swift
import Foundation

let delegate = HelperService()
let listener = NSXPCListener(machServiceName: helperMachServiceName)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
```

- [ ] **Step 5: Build the helper**

Run: `xcodebuild -project ProcessManager.xcodeproj -scheme com.processmanager.helper -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat: root helper XPC service (terminate)"
```

---

### Task 13: Helper validates the calling client's code signature

**Files:**
- Modify: `ProcessManagerHelper/HelperService.swift`
- Create: `ProcessManagerHelper/CodeSignatureCheck.swift`

**Interfaces:**
- Produces: `func connectionIsTrusted(_ connection: NSXPCConnection) -> Bool` — obtains the peer `audit_token`, builds a `SecCode` via `SecCodeCreateWithXPCMessage`/`SecCodeCopyGuestWithAttributes` using the token, and validates it against a requirement string pinning the same team identifier and a `com.processmanager.*` identifier.

- [ ] **Step 1: Write `CodeSignatureCheck.swift`**

```swift
import Foundation
import Security

// Replace TEAMID with your Developer Team ID (or the self-signed cert's identifier).
private let requirementString =
    "identifier \"com.processmanager.app\" and certificate leaf[subject.OU] = \"TEAMID\""

func connectionIsTrusted(_ connection: NSXPCConnection) -> Bool {
    var token = connection.auditToken
    let tokenData = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
    let attrs = [kSecGuestAttributeAudit: tokenData] as CFDictionary

    var code: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess,
          let code else { return false }

    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(requirementString as CFString, [], &requirement) == errSecSuccess,
          let requirement else { return false }

    return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
}
```

- [ ] **Step 2: Enforce it in the listener**

In `HelperService.listener(_:shouldAcceptNewConnection:)`, add as the first line:
```swift
guard connectionIsTrusted(c) else { return false }
```

- [ ] **Step 3: Note on `auditToken`**

`NSXPCConnection.auditToken` is available but declared private in older headers; expose it via a small bridging category if the compiler rejects it:
```swift
// ProcessManagerHelper/NSXPCConnection+Audit.swift
import Foundation
extension NSXPCConnection { @objc var auditToken: audit_token_t { self.value(forKey: "auditToken") as! audit_token_t } }
```
(If the direct property compiles, skip this file.)

- [ ] **Step 4: Build**

Run: `xcodebuild -project ProcessManager.xcodeproj -scheme com.processmanager.helper -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: helper validates caller code signature before acting"
```

---

### Task 14: Register the helper via SMAppService + bundle embedding + signing

**Files:**
- Create: `ProcessManager/Resources/com.processmanager.helper.plist` (launchd daemon plist)
- Modify: `ProcessManager.xcodeproj` build phases (copy helper into `Contents/Library/LaunchDaemons` layout, copy plist), signing settings.
- Create: `ProcessManager/HelperInstaller.swift`

**Interfaces:**
- Produces: `enum HelperInstaller { static func status() -> SMAppService.Status; static func register() throws; static func unregister() throws }` keyed on the daemon plist name.

- [ ] **Step 1: Write the daemon plist `com.processmanager.helper.plist`**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.processmanager.helper</string>
  <key>BundleProgram</key><string>Contents/MacOS/com.processmanager.helper</string>
  <key>MachServices</key><dict><key>com.processmanager.helper</key><true/></dict>
</dict></plist>
```

- [ ] **Step 2: Embed helper + plist in the app bundle**

Add a Copy Files build phase copying the helper executable to `Contents/MacOS/`, and place the plist so `SMAppService.daemon(plistName:)` can find it (bundle `Contents/Library/LaunchDaemons/com.processmanager.helper.plist`). Set both app and helper to sign with the same Team (Developer ID or self-signed) so the requirement in Task 13 matches; replace `TEAMID` in `CodeSignatureCheck.swift` with the real value.

- [ ] **Step 3: Write `HelperInstaller.swift`**

```swift
import ServiceManagement

enum HelperInstaller {
    private static let plistName = "com.processmanager.helper.plist"
    static func status() -> SMAppService.Status { SMAppService.daemon(plistName: plistName).status }
    static func register() throws { try SMAppService.daemon(plistName: plistName).register() }
    static func unregister() throws { try SMAppService.daemon(plistName: plistName).unregister() }
}
```

- [ ] **Step 4: Add install UI**

In `ContentView`, on appear check `HelperInstaller.status()`. If not `.enabled`, show a banner "Root helper not installed" with an "Install" button calling `try HelperInstaller.register()`, and instruct the user to approve it in System Settings → General → Login Items → Allow in the background.

- [ ] **Step 5: Manual verification**

Build & run, click Install, approve in Login Items. Confirm `HelperInstaller.status() == .enabled` (log it).
Run: `sudo launchctl list | grep com.processmanager.helper`
Expected: the daemon is listed.

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat: register root helper via SMAppService"
```

---

### Task 15: Route root/other-user kills through the helper + EPERM retry

**Files:**
- Create: `ProcessManager/HelperKiller.swift`
- Modify: `ProcessManager/KillCoordinator.swift`

**Interfaces:**
- Consumes: `HelperProtocol`, `helperMachServiceName`, `Killer`, `KillError`, `isOwnUser`.
- Produces: `struct HelperKiller: Killer` — opens an `NSXPCConnection(machServiceName:options:.privileged)`, calls `terminate`, maps failures to `KillError`.
- Modifies `KillCoordinator.kill` so that: own-user → `DirectKiller`; non-own-user → `HelperKiller`; and a `DirectKiller` `.permissionDenied` transparently retries via `HelperKiller`.

- [ ] **Step 1: Write `HelperKiller.swift`**

```swift
import Foundation
import ProcessCore

struct HelperKiller: Killer {
    func terminate(pid: Int32, signal: KillSignal) async throws {
        let conn = NSXPCConnection(machServiceName: helperMachServiceName, options: .privileged)
        conn.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        conn.resume()
        defer { conn.invalidate() }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            guard let proxy = conn.remoteObjectProxyWithErrorHandler({ err in
                cont.resume(throwing: KillError.failed(-1))
            }) as? HelperProtocol else {
                cont.resume(throwing: KillError.failed(-1)); return
            }
            proxy.terminate(pid: pid, signal: signal.rawValue) { ok, msg in
                ok ? cont.resume() : cont.resume(throwing: KillError.failed(-1))
            }
        }
    }
}
```

- [ ] **Step 2: Update `KillCoordinator.kill`**

```swift
func kill(_ snapshot: ProcSnapshot, signal: KillSignal) async {
    let viaHelper = HelperKiller()
    do {
        if isOwnUser(snapshot.uid) {
            do { try await DirectKiller().terminate(pid: snapshot.pid, signal: signal) }
            catch KillError.permissionDenied { try await viaHelper.terminate(pid: snapshot.pid, signal: signal) }
        } else {
            try await viaHelper.terminate(pid: snapshot.pid, signal: signal)
        }
        lastError = nil
    } catch KillError.noSuchProcess {
        lastError = nil
    } catch {
        lastError = "Failed to kill \(snapshot.name) (\(snapshot.pid)): \(error)"
    }
}
```

- [ ] **Step 3: Manual verification (full kill)**

With the helper installed: start a root process, e.g. `sudo sleep 600 &`. In the app, right-click it → Kill (SIGKILL).
Expected: the root process dies (routed through the helper); no permission error.

- [ ] **Step 4: Build and commit**

Run: `xcodebuild -project ProcessManager.xcodeproj -scheme ProcessManager -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

```bash
git add -A && git commit -m "feat: route root/other-user kills through signed helper"
```

---

## Definition of Done (Slice 1)

- `cd ProcessCore && swift test` — all unit + integration tests green.
- App launches, shows a live process tree refreshing ~1s, with PID/name/CPU%/memory/user columns.
- Root rows tinted; new processes flash green, exiting processes flash red.
- Search filters the tree while keeping ancestors of matches.
- Right-click terminate/kill works for own-user processes directly and for root/other-user processes via the approved helper.
- Expansion and selection survive refreshes.

## Spec traceability

| Spec requirement | Task(s) |
|---|---|
| Enumerate processes (libproc) | 1, 3 |
| Process tree (parent→children, orphan→root) | 4 |
| CPU% + memory per process | 3, 5, 9 |
| Color highlighting (root tint, new/dying flash) | 5, 9 |
| Search / filter keeping ancestors | 10 |
| Terminate (SIGTERM) / Kill (SIGKILL) | 7, 11, 15 |
| Own-user direct kill | 7, 11 |
| Root/other-user kill via helper | 12–15 |
| Helper validates caller signature | 13 |
| Preserve expansion + selection | 6, 9 |
| Node identity via (pid, startTime) | 2 |
| Errors surfaced, never silent | 7, 11, 15 |
