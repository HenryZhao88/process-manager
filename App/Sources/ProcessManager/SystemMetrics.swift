import Darwin
import Foundation
import IOKit
import Observation

struct CPUTicks: Sendable, Equatable {
    let busy: UInt64
    let total: UInt64
}

struct SystemMetricsSample: Sendable, Equatable {
    let cpuTicks: CPUTicks?
    let gpuPercent: Double?
    let memoryUsedBytes: UInt64
    let memoryTotalBytes: UInt64
}

protocol SystemMetricsSource: Sendable {
    func sample() -> SystemMetricsSample
}

/// Reads host-wide counters directly from Mach and the active graphics driver.
/// These are system totals; summing per-process values would omit kernel work,
/// double-count shared memory, and normalize CPU differently.
struct DarwinSystemMetricsSource: SystemMetricsSource {
    func sample() -> SystemMetricsSample {
        let memory = memoryUsage()
        return SystemMetricsSample(
            cpuTicks: cpuTicks(),
            gpuPercent: gpuUsage(),
            memoryUsedBytes: memory.used,
            memoryTotalBytes: memory.total
        )
    }

    private func cpuTicks() -> CPUTicks? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &info,
            &infoCount
        )
        guard result == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: info)),
                vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            )
        }

        var busy: UInt64 = 0
        var total: UInt64 = 0
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            let user = UInt64(info[base + Int(CPU_STATE_USER)])
            let system = UInt64(info[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt64(info[base + Int(CPU_STATE_NICE)])
            let idle = UInt64(info[base + Int(CPU_STATE_IDLE)])
            busy += user + system + nice
            total += user + system + nice + idle
        }
        return CPUTicks(busy: busy, total: total)
    }

    private func memoryUsage() -> (used: UInt64, total: UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else {
            return (0, total)
        }

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, total) }

        // Speculative pages are immediately reclaimable and belong with free
        // pages. Inactive pages remain "used", matching system monitors.
        let availablePages = UInt64(stats.free_count) + UInt64(stats.speculative_count)
        let available = availablePages.multipliedReportingOverflow(by: UInt64(pageSize))
        let availableBytes = available.overflow ? total : min(available.partialValue, total)
        return (total - availableBytes, total)
    }

    private func gpuUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var highest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let value = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue(),
                  let statistics = value as? [String: Any]
            else { continue }

            let keys = ["Device Utilization %", "GPU Activity(%)", "GPU Activity %"]
            guard let number = keys.compactMap({ statistics[$0] as? NSNumber }).first else {
                continue
            }
            highest = max(highest ?? 0, min(max(number.doubleValue, 0), 100))
        }
        return highest
    }
}

@MainActor
@Observable
final class SystemMetricsStore {
    private(set) var cpuPercent: Double?
    private(set) var gpuPercent: Double?
    private(set) var memoryUsedBytes: UInt64 = 0
    private(set) var memoryTotalBytes: UInt64 = 0

    func apply(previous: SystemMetricsSample?, current: SystemMetricsSample) {
        cpuPercent = Self.cpuPercent(previous: previous?.cpuTicks, current: current.cpuTicks)
        gpuPercent = current.gpuPercent
        memoryUsedBytes = current.memoryUsedBytes
        memoryTotalBytes = current.memoryTotalBytes
    }

    var memoryPercent: Double? {
        guard memoryTotalBytes > 0 else { return nil }
        return min(max(Double(memoryUsedBytes) / Double(memoryTotalBytes) * 100, 0), 100)
    }

    static func cpuPercent(previous: CPUTicks?, current: CPUTicks?) -> Double? {
        guard let previous, let current,
              current.busy >= previous.busy,
              current.total > previous.total
        else { return nil }
        let busyDelta = current.busy - previous.busy
        let totalDelta = current.total - previous.total
        return min(max(Double(busyDelta) / Double(totalDelta) * 100, 0), 100)
    }
}
