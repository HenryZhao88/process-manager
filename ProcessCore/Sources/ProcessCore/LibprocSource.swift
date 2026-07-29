import Foundation
import CProcBridge

public struct LibprocSource: ProcessSource {
    public init() {}

    public func sample() throws -> [ProcSnapshot] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = pm_list_pids(&pids, Int32(pids.count))
        guard n > 0 else { return [] }

        var result: [ProcSnapshot] = []
        result.reserveCapacity(Int(n))
        for i in 0..<Int(n) {
            let pid = pids[i]
            if pid == 0 { continue }
            var info = pm_proc_t()
            guard pm_proc_info(pid, &info) == 0 else { continue } // exited mid-scan
            let name = withUnsafeBytes(of: info.name) { raw -> String in
                String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            let path = withUnsafeBytes(of: info.path) { raw -> String in
                String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            let start = TimeInterval(info.start_sec) + TimeInterval(info.start_usec) / 1_000_000
            result.append(ProcSnapshot(
                pid: info.pid, ppid: info.ppid, uid: info.uid, name: name, path: path,
                cpuNanos: info.cpu_ns, residentBytes: info.resident_bytes,
                threadCount: info.thread_count, status: info.status, startTime: start,
                taskInfoValid: info.task_info_ok == 1,
                attachable: info.attachable == 1,
                codeSignFlags: info.cs_flags))
        }
        return result
    }
}
