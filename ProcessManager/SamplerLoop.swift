import Foundation
import ProcessCore

/// Drives periodic sampling on a background executor and applies each snapshot
/// to the (main-actor) store. Passes the raw previous snapshot (not tree-derived
/// state) so ProcessStore's dying-retention/CPU-delta logic stays correct.
@MainActor
final class SamplerLoop {
    private let store: ProcessStore
    private let source: ProcessSource
    private let interval: TimeInterval
    private var task: Task<Void, Never>?
    private var previous: [ProcSnapshot]?

    init(store: ProcessStore, source: ProcessSource, interval: TimeInterval = 1.0) {
        self.store = store
        self.source = source
        self.interval = interval
    }

    func start() {
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let src = self.source
                let current = try? await Task.detached { try src.sample() }.value
                if let current {
                    self.store.apply(previous: self.previous, current: current, interval: self.interval)
                    self.previous = current
                }
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
