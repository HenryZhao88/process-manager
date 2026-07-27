public enum ProcSortMode: String, CaseIterable, Sendable, Hashable {
    case name, cpu, memory
}

/// Recursively sorts a process tree's roots and each node's children by `mode`.
/// `cpu` supplies a node's CPU% (which lives in the diff, not the snapshot, so
/// buildTree can't sort by it). Name sorts A→Z case-insensitively (tie: pid);
/// cpu/memory sort high→low (tie: name). Structure/parentage is unchanged.
public func sortTree(_ nodes: [ProcNode], by mode: ProcSortMode,
                     cpu: (ProcID) -> Double) -> [ProcNode] {
    func ordered(_ ns: [ProcNode]) -> [ProcNode] {
        let sorted: [ProcNode]
        switch mode {
        case .name:
            sorted = ns.sorted { a, b in
                let na = a.snapshot.name.lowercased(), nb = b.snapshot.name.lowercased()
                return na == nb ? a.snapshot.pid < b.snapshot.pid : na < nb
            }
        case .cpu:
            sorted = ns.sorted { a, b in
                let ca = cpu(a.id), cb = cpu(b.id)
                return ca == cb ? a.snapshot.name.lowercased() < b.snapshot.name.lowercased() : ca > cb
            }
        case .memory:
            sorted = ns.sorted { a, b in
                let ma = a.snapshot.residentBytes, mb = b.snapshot.residentBytes
                return ma == mb ? a.snapshot.name.lowercased() < b.snapshot.name.lowercased() : ma > mb
            }
        }
        return sorted.map { ProcNode(snapshot: $0.snapshot, children: ordered($0.children)) }
    }
    return ordered(nodes)
}
