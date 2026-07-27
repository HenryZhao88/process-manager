import XCTest
@testable import ProcessCore

private func snap(_ pid: Int32, _ name: String, mem: UInt64 = 0) -> ProcSnapshot {
    ProcSnapshot(pid: pid, ppid: 1, uid: 0, name: name, path: "", cpuNanos: 0,
                 residentBytes: mem, threadCount: 1, status: 2, startTime: 0)
}
private func node(_ pid: Int32, _ name: String, mem: UInt64 = 0, _ kids: [ProcNode] = []) -> ProcNode {
    ProcNode(snapshot: snap(pid, name, mem: mem), children: kids)
}

final class SortTreeTests: XCTestCase {
    func testSortByNameCaseInsensitive() {
        let t = [node(3, "Zebra"), node(1, "apple"), node(2, "Banana")]
        let s = sortTree(t, by: .name) { _ in 0 }
        XCTAssertEqual(s.map(\.snapshot.name), ["apple", "Banana", "Zebra"])
    }

    func testSortByMemoryDescending() {
        let t = [node(1, "a", mem: 100), node(2, "b", mem: 900), node(3, "c", mem: 500)]
        let s = sortTree(t, by: .memory) { _ in 0 }
        XCTAssertEqual(s.map(\.snapshot.pid), [2, 3, 1])
    }

    func testSortByCpuDescendingUsingLookup() {
        let t = [node(1, "a"), node(2, "b"), node(3, "c")]
        let cpu: [ProcID: Double] = [
            ProcID(pid: 1, startTime: 0): 5,
            ProcID(pid: 2, startTime: 0): 90,
            ProcID(pid: 3, startTime: 0): 40,
        ]
        let s = sortTree(t, by: .cpu) { cpu[$0] ?? 0 }
        XCTAssertEqual(s.map(\.snapshot.pid), [2, 3, 1])
    }

    func testSortsChildrenRecursively() {
        let t = [node(1, "root", mem: 0, [node(10, "y"), node(11, "x")])]
        let s = sortTree(t, by: .name) { _ in 0 }
        XCTAssertEqual(s[0].children.map(\.snapshot.name), ["x", "y"])
    }

    func testPreservesStructure() {
        let t = [node(1, "root", mem: 0, [node(10, "child")])]
        let s = sortTree(t, by: .memory) { _ in 0 }
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].children.map(\.snapshot.pid), [10])
    }
}
