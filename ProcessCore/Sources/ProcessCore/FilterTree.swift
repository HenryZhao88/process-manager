import Foundation

public func filterTree(_ nodes: [ProcNode], query: String) -> [ProcNode] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    if q.isEmpty { return nodes }
    func keep(_ node: ProcNode) -> ProcNode? {
        let selfMatch = node.snapshot.name.lowercased().contains(q)
            || String(node.snapshot.pid).contains(q)
        let keptKids = node.children.compactMap(keep)
        if selfMatch || !keptKids.isEmpty {
            return ProcNode(snapshot: node.snapshot, children: keptKids)
        }
        return nil
    }
    return nodes.compactMap(keep)
}
