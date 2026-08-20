import Foundation

public enum ProcState: Sendable { case new, steady, dying }

public struct DiffEntry: Sendable {
    public let id: ProcID
    public let cpuPercent: Double
    public let state: ProcState
}

/// Calculates per-process CPU as a percentage of the whole machine. A process
/// occupying one full core on a ten-core machine therefore reports 10%, which
/// matches Task Manager's normalization rather than Activity Monitor's.
public func diff(old: [ProcSnapshot], new: [ProcSnapshot], interval: TimeInterval,
                 processorCount: Int = 1) -> [ProcID: DiffEntry] {
    let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    var out: [ProcID: DiffEntry] = [:]

    for (id, n) in newByID {
        if let o = oldByID[id] {
            var cpu = 0.0
            if interval > 0, n.cpuNanos >= o.cpuNanos {
                let capacity = Double(max(processorCount, 1))
                cpu = Double(n.cpuNanos - o.cpuNanos)
                    / (interval * 1_000_000_000 * capacity) * 100
                cpu = min(cpu, 100)
            }
            out[id] = DiffEntry(id: id, cpuPercent: cpu, state: .steady)
        } else {
            out[id] = DiffEntry(id: id, cpuPercent: 0, state: .new)
        }
    }
    for (id, _) in oldByID where newByID[id] == nil {
        out[id] = DiffEntry(id: id, cpuPercent: 0, state: .dying)
    }
    return out
}
