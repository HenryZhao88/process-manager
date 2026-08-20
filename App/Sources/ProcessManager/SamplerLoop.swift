import Foundation
import ProcessCore

/// Drives periodic sampling on a background executor and applies each snapshot
/// to the (main-actor) store. Passes the raw previous snapshot (not tree-derived
/// state) so ProcessStore's dying-retention/CPU-delta logic stays correct.
@MainActor
final class SamplerLoop {
    private let store: ProcessStore
    private let source: ProcessSource
    private let metricsStore: SystemMetricsStore
    private let metricsSource: SystemMetricsSource
    private let interval: TimeInterval
    private var task: Task<Void, Never>?
    private var previous: [ProcSnapshot]?
    private var previousMetrics: SystemMetricsSample?

    init(store: ProcessStore, source: ProcessSource,
         metricsStore: SystemMetricsStore,
         metricsSource: SystemMetricsSource = DarwinSystemMetricsSource(),
         interval: TimeInterval = 1.0) {
        self.store = store
        self.source = source
        self.metricsStore = metricsStore
        self.metricsSource = metricsSource
        self.interval = interval
    }

    func start() {
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let src = self.source
                let metricsSrc = self.metricsSource
                let samples = await Task.detached {
                    (try? src.sample(), metricsSrc.sample())
                }.value
                if let processes = samples.0 {
                    self.store.apply(
                        previous: self.previous,
                        current: processes,
                        interval: self.interval,
                        processorCount: ProcessInfo.processInfo.activeProcessorCount
                    )
                    self.previous = processes
                }
                self.metricsStore.apply(previous: self.previousMetrics, current: samples.1)
                self.previousMetrics = samples.1
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
