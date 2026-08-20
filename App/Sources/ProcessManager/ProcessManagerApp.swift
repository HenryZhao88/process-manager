import SwiftUI
import Foundation
import ProcessCore

@main
struct ProcessManagerApp: App {
    var body: some Scene {
        WindowGroup("ProcessManager") {
            ContentView()
                .frame(minWidth: 820, minHeight: 520)
        }
    }
}

struct ContentView: View {
    @State private var store = ProcessStore()
    @State private var systemMetrics = SystemMetricsStore()
    @State private var coordinator = KillCoordinator()
    @State private var loop: SamplerLoop?
    @State private var query = ""
    @State private var session = MemorySession()
    @State private var showSidebar = false
    @State private var attachableOnly = false

    private var helperReady: Bool { KillCoordinator.helperReady }

    var body: some View {
        VStack(spacing: 0) {
            // Privilege banner: green when the setuid-root helper is installed
            // (full control), red hint to run the installer otherwise.
            HStack {
                Circle().fill(helperReady ? .green : .red).frame(width: 8, height: 8)
                Text(helperReady
                     ? "Full control — root helper installed (can kill any process)"
                     : "Limited — own processes only. Run ./scripts/install.sh for full control")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("Sort", selection: $store.sortMode) {
                    Text("Name").tag(ProcSortMode.name)
                    Text("CPU").tag(ProcSortMode.cpu)
                    Text("Memory").tag(ProcSortMode.memory)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .labelsHidden()
                .onChange(of: store.sortMode) { store.resort() }
                Toggle("Attachable only", isOn: $attachableOnly)
                    .toggleStyle(.checkbox)
                    .help("Show only processes the memory editor can attach to with SIP on (non-hardened, non-Apple binaries)")
                TextField("Search name or PID", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
            .padding(8)

            SystemResourceTabs(metrics: systemMetrics)

            Divider()

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ProcessTreeView(store: store, coordinator: coordinator, query: query, attachableOnly: attachableOnly)
                    if let sel = store.selected, let node = store.node(for: sel) {
                        Divider()
                        ProcessDetailPanel(node: node, store: store, coordinator: coordinator,
                                           session: session, showSidebar: $showSidebar)
                            .frame(height: 210)
                    }
                }

                if showSidebar {
                    Divider()
                    MemorySidebar(session: session, store: store).frame(width: 340)
                }
            }
        }
        .toolbar {
            Button(action: { showSidebar.toggle() }) {
                Label("Memory", systemImage: "memorychip")
            }
            .keyboardShortcut("m", modifiers: .command)
        }
        .onAppear {
            let l = SamplerLoop(store: store, source: LibprocSource(), metricsStore: systemMetrics)
            l.start()
            loop = l
        }
        .onDisappear { loop?.stop() }
        .alert("Kill failed",
               isPresented: Binding(get: { coordinator.lastError != nil },
                                    set: { if !$0 { coordinator.lastError = nil } })) {
            Button("OK", role: .cancel) { coordinator.lastError = nil }
        } message: {
            Text(coordinator.lastError ?? "")
        }
    }
}
