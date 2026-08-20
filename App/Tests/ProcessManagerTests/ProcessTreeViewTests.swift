import XCTest
import ProcessCore
@testable import ProcessManager

final class ProcessTreeViewTests: XCTestCase {
    private func node(_ pid: Int32, _ name: String, children: [ProcNode] = []) -> ProcNode {
        ProcNode(
            snapshot: ProcSnapshot(
                pid: pid, ppid: 1, uid: 501, name: name, path: "",
                cpuNanos: 0, residentBytes: 0, threadCount: 1,
                status: 0, startTime: TimeInterval(pid)
            ),
            children: children
        )
    }

    func testFindsFirstMatchingMainProcessInDisplayOrder() {
        let tree = [
            node(1, "launchd", children: [
                node(2, "Visual Studio Code", children: [
                    node(3, "Calendar")
                ]),
                node(4, "Contacts"),
                node(5, "Calendar")
            ])
        ]

        XCTAssertEqual(firstProcessID(startingWith: "c", in: tree)?.pid, 4)
    }

    func testDoesNotMatchSubprocesses() {
        let tree = [
            node(1, "launchd", children: [
                node(2, "Visual Studio Code", children: [
                    node(3, "Python")
                ]),
                node(4, "Finder")
            ])
        ]

        XCTAssertNil(firstProcessID(startingWith: "p", in: tree))
    }

    func testMatchesLaunchdAndOrphanRootRows() {
        let tree = [
            node(1, "launchd"),
            node(8, "Preview")
        ]

        XCTAssertEqual(firstProcessID(startingWith: "l", in: tree)?.pid, 1)
        XCTAssertEqual(firstProcessID(startingWith: "p", in: tree)?.pid, 8)
    }

    func testMatchIsCaseAndDiacriticInsensitive() {
        let tree = [node(1, "Éditeur"), node(2, "Finder")]

        XCTAssertEqual(firstProcessID(startingWith: "e", in: tree)?.pid, 1)
        XCTAssertEqual(firstProcessID(startingWith: "F", in: tree)?.pid, 2)
    }

    func testReturnsNilWhenNoProcessStartsWithLetter() {
        XCTAssertNil(firstProcessID(startingWith: "z", in: [node(1, "Finder")]))
        XCTAssertNil(firstProcessID(startingWith: "", in: [node(1, "Finder")]))
    }
}
