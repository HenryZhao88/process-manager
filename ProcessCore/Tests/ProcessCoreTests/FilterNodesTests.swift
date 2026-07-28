import XCTest
@testable import ProcessCore

private func snap(_ pid: Int32, _ name: String, attachable: Bool) -> ProcSnapshot {
    ProcSnapshot(pid: pid, ppid: 1, uid: 0, name: name, path: "", cpuNanos: 0,
                 residentBytes: 0, threadCount: 1, status: 2, startTime: 0, attachable: attachable)
}
private func node(_ pid: Int32, _ name: String, attachable: Bool, _ kids: [ProcNode] = []) -> ProcNode {
    ProcNode(snapshot: snap(pid, name, attachable: attachable), children: kids)
}

final class FilterNodesTests: XCTestCase {
    func testKeepsOnlyAttachableRoots() {
        let t = [node(1, "a", attachable: true), node(2, "b", attachable: false)]
        let f = filterNodes(t) { $0.attachable }
        XCTAssertEqual(f.map(\.snapshot.pid), [1])
    }

    func testKeepsNonAttachableAncestorOfAttachableChild() {
        // A hardened parent (not attachable) whose child IS attachable must stay
        // so the child remains reachable in the tree.
        let t = [node(1, "chrome", attachable: false, [node(10, "helper", attachable: true)])]
        let f = filterNodes(t) { $0.attachable }
        XCTAssertEqual(f.map(\.snapshot.pid), [1])
        XCTAssertEqual(f[0].children.map(\.snapshot.pid), [10])
    }

    func testDropsBranchWithNoAttachable() {
        let t = [node(1, "x", attachable: false, [node(10, "y", attachable: false)]),
                 node(2, "z", attachable: true)]
        let f = filterNodes(t) { $0.attachable }
        XCTAssertEqual(f.map(\.snapshot.pid), [2])
    }
}
