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

    func testFirstSampleHasNoNewFlash() {
        let store = ProcessStore()
        store.apply(previous: nil, current: [s(1, 0), s(10, 1)], interval: 1)
        XCTAssertEqual(store.state(for: ProcID(pid: 1, startTime: 0)), .steady)
        XCTAssertEqual(store.state(for: ProcID(pid: 10, startTime: 0)), .steady)
    }

    func testApplyNormalizesCPUAcrossProcessors() {
        let store = ProcessStore()
        store.apply(
            previous: [s(10, 1, cpu: 0)],
            current: [s(10, 1, cpu: 1_000_000_000)],
            interval: 1,
            processorCount: 10
        )

        XCTAssertEqual(store.cpuPercent(for: ProcID(pid: 10, startTime: 0)),
                       10, accuracy: 0.01)
    }

    func testDyingNodeRetainedOneCycleThenDropped() {
        let store = ProcessStore()
        store.apply(previous: nil, current: [s(1, 0), s(10, 1)], interval: 1)
        // pid 10 exits: it must still appear in the tree, marked .dying, for one refresh.
        store.apply(previous: [s(1, 0), s(10, 1)], current: [s(1, 0)], interval: 1)
        XCTAssertEqual(store.state(for: ProcID(pid: 10, startTime: 0)), .dying)
        XCTAssertTrue(store.tree[0].children.map(\.snapshot.pid).contains(10),
                      "dying node retained one cycle for the red flash")
        // Next refresh: pid 10 gone from both snapshots -> dropped.
        store.apply(previous: [s(1, 0)], current: [s(1, 0)], interval: 1)
        XCTAssertFalse(store.tree[0].children.map(\.snapshot.pid).contains(10))
    }

    func testDyingNodeDroppedIfPidReused() {
        let store = ProcessStore()
        store.apply(previous: nil, current: [s(1, 0), s(10, 1)], interval: 1)
        // Next cycle: original pid 10 (startTime 0) exited, but pid 10 was reused
        // by a NEW process (startTime 999). The dead one must NOT be retained.
        let reused = ProcSnapshot(pid: 10, ppid: 1, uid: 0, name: "reused", path: "",
                                  cpuNanos: 0, residentBytes: 0, threadCount: 1,
                                  status: 2, startTime: 999)
        store.apply(previous: [s(1, 0), s(10, 1)], current: [s(1, 0), reused], interval: 1)
        let pid10Nodes = store.tree[0].children.filter { $0.snapshot.pid == 10 }
        XCTAssertEqual(pid10Nodes.count, 1) // only the live reused one; no cross-contamination
        XCTAssertEqual(pid10Nodes.first?.snapshot.startTime, 999)
    }
}
