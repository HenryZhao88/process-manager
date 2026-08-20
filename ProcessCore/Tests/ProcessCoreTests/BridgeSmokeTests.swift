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

    func testProcInfoCPUTimeIsReportedInNanoseconds() {
        // Compare two independent kernel interfaces for this test process. The
        // bridge contract says cpu_ns, while proc_taskinfo returns Mach ticks
        // on platforms whose timebase is not 1:1 (including Apple silicon).
        var info = pm_proc_t()
        XCTAssertEqual(pm_proc_info(getpid(), &info), 0)

        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        let microseconds = Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
        let expectedNanos = seconds * 1_000_000_000 + microseconds * 1_000

        XCTAssertGreaterThan(Double(info.cpu_ns), expectedNanos * 0.8)
        XCTAssertLessThan(Double(info.cpu_ns), expectedNanos * 1.2)
    }
}
