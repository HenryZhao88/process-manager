public struct ProcNode: Sendable, Identifiable {
    public var snapshot: ProcSnapshot
    public var children: [ProcNode]
    public var id: ProcID { snapshot.id }
    public init(snapshot: ProcSnapshot, children: [ProcNode] = []) {
        self.snapshot = snapshot; self.children = children
    }
}
