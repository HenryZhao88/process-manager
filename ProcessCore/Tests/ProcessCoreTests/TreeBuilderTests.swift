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

    func testSelfParentingDoesNotCrash() {
        // A process listed as its own parent must not recurse infinitely.
        let tree = buildTree([snap(1, 0), snap(5, 5)])
        XCTAssertEqual(tree.map(\.snapshot.pid), [1]) // pid 5 is not a root and self-references; excluded, no crash
    }

    func testCycleTerminates() {
        // 20 -> 21 -> 20 with no external root anchor: must terminate, not hang.
        let tree = buildTree([snap(20, 21), snap(21, 20)])
        XCTAssertTrue(tree.isEmpty)
    }
}
