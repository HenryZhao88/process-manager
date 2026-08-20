import XCTest
@testable import ProcessCore

private func s(_ pid: Int32, cpu: UInt64) -> ProcSnapshot {
    ProcSnapshot(pid: pid, ppid: 1, uid: 0, name: "p", path: "", cpuNanos: cpu,
                 residentBytes: 0, threadCount: 1, status: 2, startTime: 0)
}

final class DiffEngineTests: XCTestCase {
    func testNewProcess() {
        let d = diff(old: [], new: [s(10, cpu: 0)], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]?.state, .new)
    }
    func testDyingProcess() {
        let d = diff(old: [s(10, cpu: 0)], new: [], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]?.state, .dying)
    }
    func testSingleFullCoreIsNormalizedAcrossMachine() {
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 1_000_000_000)],
                     interval: 1, processorCount: 10)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 10, accuracy: 0.01)
    }
    func testMultipleCoresRemainOnWholeMachineScale() {
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 2_000_000_000)],
                     interval: 1, processorCount: 10)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 20, accuracy: 0.01)
    }
    func testCpuIsCappedAtOneHundredPercent() {
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 12_000_000_000)],
                     interval: 1, processorCount: 10)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 100, accuracy: 0.01)
    }
    func testZeroIntervalGivesZeroCpu() {
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 5)], interval: 0)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 0)
    }
    func testCpuUnderflowGuarded() {
        // new < old must NOT trap UInt64; cpu clamps to 0, state stays steady.
        let d = diff(old: [s(10, cpu: 1_000_000_000)], new: [s(10, cpu: 50)], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 0)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.state, .steady)
    }

    func testNegativeIntervalGivesZeroCpu() {
        let d = diff(old: [s(10, cpu: 0)], new: [s(10, cpu: 5_000_000_000)], interval: -1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 0)
    }

    func testEqualCpuGivesZero() {
        let d = diff(old: [s(10, cpu: 500)], new: [s(10, cpu: 500)], interval: 1)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.cpuPercent, 0)
        XCTAssertEqual(d[ProcID(pid: 10, startTime: 0)]!.state, .steady)
    }
}
