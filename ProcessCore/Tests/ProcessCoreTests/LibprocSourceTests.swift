import XCTest
import Foundation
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
        // Spawn a child, confirm it appears, kill it, confirm a later sample
        // omits it and never throws (exercises the skip-on-vanish path).
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let childPid = p.processIdentifier

        let src = LibprocSource()
        let appeared = try src.sample().contains { $0.pid == childPid }
        XCTAssertTrue(appeared, "spawned child should appear in a sample")

        p.terminate()          // SIGTERM
        p.waitUntilExit()      // ensure it's gone before re-sampling

        // sample() must not throw even though childPid is now vanishing/gone,
        // and the dead pid must not appear.
        var gone = false
        for _ in 0..<20 {
            let snaps = try src.sample()
            if !snaps.contains(where: { $0.pid == childPid }) { gone = true; break }
        }
        XCTAssertTrue(gone, "killed child should disappear from samples without sample() throwing")
    }
}
