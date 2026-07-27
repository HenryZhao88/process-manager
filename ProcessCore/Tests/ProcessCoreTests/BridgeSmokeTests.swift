import XCTest
import CProcBridge

final class BridgeSmokeTests: XCTestCase {
    func testListPidsIncludesSelf() {
        var buf = [pid_t](repeating: 0, count: 4096)
        let n = pm_list_pids(&buf, Int32(buf.count))
        XCTAssertGreaterThan(n, 0)
        XCTAssertTrue(buf[0..<Int(n)].contains(getpid()))
    }

    func testProcInfoForSelf() {
        var info = pm_proc_t()
        XCTAssertEqual(pm_proc_info(getpid(), &info), 0)
        XCTAssertEqual(info.pid, getpid())
        XCTAssertGreaterThan(info.resident_bytes, 0)
        XCTAssertFalse(String(cString: withUnsafeBytes(of: info.name) { $0.baseAddress!.assumingMemoryBound(to: CChar.self) }).isEmpty)
        XCTAssertEqual(info.task_info_ok, 1)
    }
}
