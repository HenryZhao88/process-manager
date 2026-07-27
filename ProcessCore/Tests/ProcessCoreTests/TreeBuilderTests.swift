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

    func testRootedSelfParentTerminates() {
        // pid 5 is a child of root 1 AND lists itself as parent (duplicate pid 5
        // entry). Without the visited guard, descending into pid 5 recurses forever.
        let tree = buildTree([snap(1, 0), snap(5, 1), snap(5, 5)])
        XCTAssertEqual(tree.map(\.snapshot.pid), [1])
        XCTAssertEqual(tree[0].children.map(\.snapshot.pid), [5])
        XCTAssertTrue(tree[0].children[0].children.isEmpty) // self-edge cut by guard
    }

    func testRootedCycleTerminates() {
        // root 1 -> 20 -> 21 -> (back-edge to 20). Duplicate pid 20 (ppid 1 and
        // ppid 21) forms a cycle reachable from the root; without the guard this hangs.
        let tree = buildTree([snap(1, 0), snap(20, 1), snap(21, 20), snap(20, 21)])
        XCTAssertEqual(tree.map(\.snapshot.pid), [1])
        XCTAssertEqual(tree[0].children.map(\.snapshot.pid), [20])
        XCTAssertEqual(tree[0].children[0].children.map(\.snapshot.pid), [21])
        XCTAssertTrue(tree[0].children[0].children[0].children.isEmpty) // back-edge cut
    }
}
