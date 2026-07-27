public func buildTree(_ snaps: [ProcSnapshot]) -> [ProcNode] {
    let present = Set(snaps.map(\.pid))
    var childrenByPid: [Int32: [ProcSnapshot]] = [:]
    var roots: [ProcSnapshot] = []
    for s in snaps {
        if s.ppid == 0 || s.pid == 1 || !present.contains(s.ppid) {
            roots.append(s)
        } else {
            childrenByPid[s.ppid, default: []].append(s)
        }
    }
    var visited = Set<Int32>()
    func node(_ s: ProcSnapshot) -> ProcNode {
        visited.insert(s.pid)
        let kids = (childrenByPid[s.pid] ?? [])
            .filter { !visited.contains($0.pid) }   // break cycles / self-parent
            .sorted { ($0.pid, $0.name) < ($1.pid, $1.name) }
            .map(node)
        return ProcNode(snapshot: s, children: kids)
    }
    return roots.sorted { ($0.pid, $0.name) < ($1.pid, $1.name) }.map(node)
}
