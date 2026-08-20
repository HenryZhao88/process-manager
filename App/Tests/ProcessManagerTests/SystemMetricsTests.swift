import XCTest
@testable import ProcessManager

@MainActor
final class SystemMetricsTests: XCTestCase {
    func testCPUUsesHostTickDeltasAndNormalizesToOneHundredPercent() {
        let previous = CPUTicks(busy: 1_000, total: 2_000)
        let current = CPUTicks(busy: 1_250, total: 2_500)

        XCTAssertEqual(
            SystemMetricsStore.cpuPercent(previous: previous, current: current) ?? -1,
            50,
            accuracy: 0.001
        )
    }

    func testFirstCPUSampleHasNoInventedUsage() {
        XCTAssertNil(SystemMetricsStore.cpuPercent(
            previous: nil,
            current: CPUTicks(busy: 100, total: 200)
        ))
    }

    func testApplyPublishesGPUAndMemoryTotals() {
        let store = SystemMetricsStore()
        let previous = SystemMetricsSample(
            cpuTicks: CPUTicks(busy: 100, total: 200),
            gpuPercent: 5,
            memoryUsedBytes: 2,
            memoryTotalBytes: 8
        )
        let current = SystemMetricsSample(
            cpuTicks: CPUTicks(busy: 125, total: 300),
            gpuPercent: 37,
            memoryUsedBytes: 6,
            memoryTotalBytes: 8
        )

        store.apply(previous: previous, current: current)

        XCTAssertEqual(store.cpuPercent ?? -1, 25, accuracy: 0.001)
        XCTAssertEqual(store.gpuPercent, 37)
        XCTAssertEqual(store.memoryUsedBytes, 6)
        XCTAssertEqual(store.memoryTotalBytes, 8)
        XCTAssertEqual(store.memoryPercent, 75)
    }

    func testCounterResetDoesNotReportNegativeCPU() {
        XCTAssertNil(SystemMetricsStore.cpuPercent(
            previous: CPUTicks(busy: 500, total: 1_000),
            current: CPUTicks(busy: 10, total: 20)
        ))
    }
}
