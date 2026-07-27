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
