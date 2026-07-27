import Foundation

public enum ProcState: Sendable { case new, steady, dying }

public struct DiffEntry: Sendable {
    public let id: ProcID
    public let cpuPercent: Double
    public let state: ProcState
}

public func diff(old: [ProcSnapshot], new: [ProcSnapshot], interval: TimeInterval) -> [ProcID: DiffEntry] {
    let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    var out: [ProcID: DiffEntry] = [:]

    for (id, n) in newByID {
        if let o = oldByID[id] {
            var cpu = 0.0
            if interval > 0, n.cpuNanos >= o.cpuNanos {
                cpu = Double(n.cpuNanos - o.cpuNanos) / (interval * 1_000_000_000) * 100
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
