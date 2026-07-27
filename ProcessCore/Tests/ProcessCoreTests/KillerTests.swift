import XCTest
import Foundation
@testable import ProcessCore

final class KillerTests: XCTestCase {
    func testTerminatesSpawnedChild() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let pid = p.processIdentifier

        try await DirectKiller().terminate(pid: pid, signal: .kill)
        p.waitUntilExit()
        XCTAssertFalse(p.isRunning)
    }

    func testNoSuchProcess() async {
        do {
            try await DirectKiller().terminate(pid: 999_999, signal: .term)
            XCTFail("expected error")
        } catch let e as KillError {
            XCTAssertEqual(e, .noSuchProcess)
        } catch { XCTFail("wrong error \(error)") }
    }

    func testIsOwnUser() {
        XCTAssertTrue(isOwnUser(getuid()))
        XCTAssertFalse(isOwnUser(getuid() &+ 1))
    }
}
