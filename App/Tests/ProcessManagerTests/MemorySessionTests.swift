import XCTest
@testable import ProcessManager

@MainActor
final class MemorySessionTests: XCTestCase {
    private func client(_ lines: [String]) -> MemoryClient {
        let ch = FakeChannel(); ch.toReturn = lines; return MemoryClient(channel: ch)
    }
    func testAttachThenFirstScanUpdatesCount() async {
        let s = MemorySession()
        s.attach(pid: 123, name: "test") { _ in self.client(["OK 7"]) }
        XCTAssertEqual(s.attachedPID, 123)
        s.valueType = .i32
        await s.firstScan(value: "100")
        XCTAssertEqual(s.resultCount, 7)
        XCTAssertEqual(s.status, .attached)
    }
    func testAttachFailureSetsError() {
        let s = MemorySession()
        s.attach(pid: 9, name: "x") { _ in throw MemoryError.attachFailed }
        XCTAssertEqual(s.status, .error)
        XCTAssertNotNil(s.errorMessage)
    }
    func testDetachClosesHelper() {
        var made: FakeChannel?
        let s = MemorySession()
        s.attach(pid: 1, name: "x") { _ in let c = FakeChannel(); made = c; return MemoryClient(channel: c) }
        s.detach()
        XCTAssertEqual(s.status, .idle)
        XCTAssertEqual(made?.closed, true)
    }
    func testFailedFreezeSetsErrorNoState() async {
        let s = MemorySession()
        s.attach(pid: 1, name: "x") { _ in self.client(["ERR freeze"]) }
        await s.toggleFreeze(address: 0x1000, value: "5")
        XCTAssertNil(s.frozen[0x1000])
        XCTAssertNotNil(s.errorMessage)
    }
    func testFirstScanSendsLimitWhenEnabled() async {
        let ch = FakeChannel(); ch.toReturn = ["OK 5 CAPPED", "RES 0"]
        let s = MemorySession()
        s.attach(pid: 1, name: "x") { _ in MemoryClient(channel: ch) }
        s.valueType = .i32; s.limitEnabled = true; s.limit = 1000
        await s.firstScan(value: "7")
        XCTAssertEqual(ch.sent.first { $0.hasPrefix("scan first") }, "scan first i32 7 1000")
        XCTAssertTrue(s.capped)
    }
    func testReattachResetsFrozenAndCapped() async {
        let s = MemorySession()
        s.attach(pid: 1, name: "a") { _ in self.client(["OK 5 CAPPED", "RES 0", "OK"]) }
        await s.firstScan(value: "1")
        XCTAssertTrue(s.capped)
        await s.toggleFreeze(address: 0x10, value: "5")
        XCTAssertEqual(s.frozen[0x10], "5")
        s.attach(pid: 2, name: "b") { _ in self.client([]) }
        XCTAssertTrue(s.frozen.isEmpty)
        XCTAssertFalse(s.capped)
        XCTAssertEqual(s.attachedPID, 2)
    }

    func testWriteAllWritesEachAddress() async {
        let ch = FakeChannel()
        // per write: "OK" then reloadPage "RES 0"
        ch.toReturn = ["OK", "RES 0", "OK", "RES 0", "OK", "RES 0"]
        let s = MemorySession()
        s.attach(pid: 1, name: "x") { _ in MemoryClient(channel: ch) }
        s.valueType = .i32
        await s.writeAll(addresses: [0x10, 0x20, 0x30], value: "7")
        let writes = ch.sent.filter { $0.hasPrefix("write") }
        XCTAssertEqual(writes.count, 3)
        XCTAssertTrue(writes.contains("write 0x10 i32 7"))
    }

    func testFreezeAllFreezesEachSelected() async {
        let ch = FakeChannel(); ch.toReturn = ["OK", "OK"]
        let s = MemorySession()
        s.attach(pid: 1, name: "x") { _ in MemoryClient(channel: ch) }
        await s.freezeAll(addresses: [0x10, 0x20], value: "5")
        XCTAssertEqual(s.frozen.count, 2)
        XCTAssertEqual(s.frozen[0x10], "5")
    }
}
