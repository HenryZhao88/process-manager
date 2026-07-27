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
