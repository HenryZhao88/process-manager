import XCTest
@testable import ProcessManager

/// A scripted channel: returns queued lines, records what was sent.
final class FakeChannel: HelperChannel, @unchecked Sendable {
    var sent: [String] = []
    var toReturn: [String] = []
    var closed = false
    func send(_ line: String) throws { sent.append(line) }
    func recvLine() throws -> String { toReturn.isEmpty ? "" : toReturn.removeFirst() }
    func close() { closed = true }
}

final class MemoryClientTests: XCTestCase {
    func testFirstScanParsesCountAndCapped() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 42 CAPPED"]
        let c = MemoryClient(channel: ch)
        let r = try c.firstScan(type: .i32, value: "100")
        XCTAssertEqual(ch.sent.last, "scan first i32 100")
        XCTAssertEqual(r.count, 42); XCTAssertTrue(r.capped)
    }
    func testNextScanExactSendsValue() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 3"]
        let c = MemoryClient(channel: ch)
        let n = try c.nextScan(op: .exact, value: "7")
        XCTAssertEqual(ch.sent.last, "scan next exact 7")
        XCTAssertEqual(n, 3)
    }
    func testNextScanDecreasedNoValue() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 5"]
        let c = MemoryClient(channel: ch)
        _ = try c.nextScan(op: .decreased, value: nil)
        XCTAssertEqual(ch.sent.last, "scan next decreased")
    }
    func testResultsParsed() throws {
        let ch = FakeChannel(); ch.toReturn = ["RES 2", "0x1000 100", "0x2000 100"]
        let c = MemoryClient(channel: ch)
        let rs = try c.results(offset: 0, limit: 2)
        XCTAssertEqual(rs.map(\.address), [0x1000, 0x2000])
        XCTAssertEqual(rs[0].value, "100")
    }
    func testErrorResponseThrows() throws {
        let ch = FakeChannel(); ch.toReturn = ["ERR write"]
        let c = MemoryClient(channel: ch)
        XCTAssertThrowsError(try c.write(address: 0x10, type: .i32, value: "1"))
    }
    func testMalformedResultAddressThrows() {
        let ch = FakeChannel(); ch.toReturn = ["RES 1", "abc1000 100"]
        let c = MemoryClient(channel: ch)
        XCTAssertThrowsError(try c.results(offset: 0, limit: 1))
    }
    func testFirstScanWithLimitFormatsCommand() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 5 CAPPED"]
        let c = MemoryClient(channel: ch)
        _ = try c.firstScan(type: .i32, value: "7", limit: 1000)
        XCTAssertEqual(ch.sent.last, "scan first i32 7 1000")
    }
    func testFirstScanNoLimitOmitsIt() throws {
        let ch = FakeChannel(); ch.toReturn = ["OK 5"]
        let c = MemoryClient(channel: ch)
        _ = try c.firstScan(type: .i32, value: "7")
        XCTAssertEqual(ch.sent.last, "scan first i32 7")
    }
}
