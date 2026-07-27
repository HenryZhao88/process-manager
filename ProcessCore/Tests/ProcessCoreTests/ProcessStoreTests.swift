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
