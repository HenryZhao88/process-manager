import Foundation
import Observation

@MainActor
@Observable
public final class ProcessStore {
    public private(set) var tree: [ProcNode] = []
    public private(set) var diffByID: [ProcID: DiffEntry] = [:]
    public var expanded: Set<ProcID> = []
    public var selected: ProcID?

    public init() {}

    public func apply(previous: [ProcSnapshot]?, current: [ProcSnapshot], interval: TimeInterval) {
        // First sample (previous == nil): baseline == current so nothing
        // falsely flashes .new (or .dying) on launch.
        let baseline = previous ?? current
        diffByID = diff(old: baseline, new: current, interval: interval)
        // Keep just-exited processes in the tree for ONE refresh so the UI can
        // flash them red (.dying); they drop on the next cycle.
        let currentIDs = Set(current.map(\.id))
        let dying = baseline.filter { !currentIDs.contains($0.id) }
        tree = buildTree(current + dying)
    }

    public func cpuPercent(for id: ProcID) -> Double { diffByID[id]?.cpuPercent ?? 0 }
    public func state(for id: ProcID) -> ProcState { diffByID[id]?.state ?? .steady }
}
