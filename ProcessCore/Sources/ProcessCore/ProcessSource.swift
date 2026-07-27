public protocol ProcessSource: Sendable {
    func sample() throws -> [ProcSnapshot]
}

public struct FixtureSource: ProcessSource {
    public var snapshots: [ProcSnapshot]
    public init(snapshots: [ProcSnapshot]) { self.snapshots = snapshots }
    public func sample() throws -> [ProcSnapshot] { snapshots }
}
