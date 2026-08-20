import Foundation
import Observation

@MainActor
@Observable
public final class ProcessStore {
    public private(set) var tree: [ProcNode] = []
    public private(set) var diffByID: [ProcID: DiffEntry] = [:]
    public var expanded: Set<ProcID> = []
    public var selected: ProcID?
    public var sortMode: ProcSortMode = .name

    public init() {}

    public func apply(previous: [ProcSnapshot]?, current: [ProcSnapshot], interval: TimeInterval,
                      processorCount: Int = 1) {
        // First sample (previous == nil): baseline == current so nothing
        // falsely flashes .new (or .dying) on launch.
        let baseline = previous ?? current
        diffByID = diff(old: baseline, new: current, interval: interval,
                        processorCount: processorCount)
        // Keep just-exited processes in the tree for ONE refresh so the UI can
        // flash them red (.dying); they drop on the next cycle.
        let currentIDs = Set(current.map(\.id))
        let currentPids = Set(current.map(\.pid))
        // Retain exited processes for one refresh — but skip any whose PID was
        // reused by a live process this cycle, since buildTree links children by
        // raw pid and would otherwise merge the two under one parent.
        let dying = baseline.filter { !currentIDs.contains($0.id) && !currentPids.contains($0.pid) }
        tree = sortTree(buildTree(current + dying), by: sortMode) { self.cpuPercent(for: $0) }
    }

    /// Re-sort the current tree in place (e.g. when the user changes sort mode),
    /// without waiting for the next sample.
    public func resort() {
        tree = sortTree(tree, by: sortMode) { self.cpuPercent(for: $0) }
    }

    public func cpuPercent(for id: ProcID) -> Double { diffByID[id]?.cpuPercent ?? 0 }
    public func state(for id: ProcID) -> ProcState { diffByID[id]?.state ?? .steady }

    /// Find the node with the given identity anywhere in the current tree.
    public func node(for id: ProcID) -> ProcNode? { firstNode { $0.snapshot.id == id } }
    /// Find the first node whose process id matches (used for parent lookup).
    public func node(pid: Int32) -> ProcNode? { firstNode { $0.snapshot.pid == pid } }

    private func firstNode(_ match: (ProcNode) -> Bool) -> ProcNode? {
        func search(_ nodes: [ProcNode]) -> ProcNode? {
            for n in nodes { if match(n) { return n }; if let f = search(n.children) { return f } }
            return nil
        }
        return search(tree)
    }
}
