import XCTest
@testable import ProcessCore

final class AttachabilityTests: XCTestCase {
    func testGetTaskAllowIsAttachableEvenIfHardened() {
        let flags = CodeSignFlags.hardenedRuntime | CodeSignFlags.getTaskAllow
        XCTAssertTrue(attachabilityReason(flags: flags, attachable: true).hasPrefix("Attachable"))
    }
    func testPlatformBinaryNotAttachable() {
        let r = attachabilityReason(flags: CodeSignFlags.platformBinary, attachable: false)
        XCTAssertTrue(r.contains("Apple platform binary"))
    }
    func testHardenedRuntimeNotAttachable() {
        let r = attachabilityReason(flags: CodeSignFlags.hardenedRuntime, attachable: false)
        XCTAssertTrue(r.contains("hardened runtime"))
    }
    func testPlainBinaryAttachable() {
        // some non-zero flag but not platform/hardened/get-task-allow
        let r = attachabilityReason(flags: 0x0200_0001, attachable: true)
        XCTAssertTrue(r.hasPrefix("Attachable"))
    }
    func testUnreadableFlags() {
        XCTAssertTrue(attachabilityReason(flags: 0, attachable: false).hasPrefix("Unknown"))
    }
}
