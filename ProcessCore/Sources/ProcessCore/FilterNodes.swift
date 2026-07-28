/// Keeps a node if its snapshot passes `keep`, or if any descendant does
/// (ancestors of kept nodes are retained so the tree stays navigable). Used for
/// the "attachable only" filter.
public func filterNodes(_ nodes: [ProcNode], keep: (ProcSnapshot) -> Bool) -> [ProcNode] {
    nodes.compactMap { node in
        let keptKids = filterNodes(node.children, keep: keep)
        if keep(node.snapshot) || !keptKids.isEmpty {
            return ProcNode(snapshot: node.snapshot, children: keptKids)
        }
        return nil
    }
}
