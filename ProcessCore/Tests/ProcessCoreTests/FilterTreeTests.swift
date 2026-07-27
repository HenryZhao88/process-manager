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
