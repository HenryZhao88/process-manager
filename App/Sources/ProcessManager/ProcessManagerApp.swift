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
    @State private var coordinator = KillCoordinator()
    @State private var loop: SamplerLoop?
    @State private var query = ""

    private var isRoot: Bool { geteuid() == 0 }

    var body: some View {
        VStack(spacing: 0) {
            // Privilege banner: green when running as root (full kill power),
            // red hint to run the setuid install step otherwise.
            HStack {
                Circle().fill(isRoot ? .green : .red).frame(width: 8, height: 8)
                Text(isRoot
                     ? "Running as root — full process control"
                     : "Not root — run scripts/install.sh, then launch from the Dock")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                TextField("Search name or PID", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            .padding(8)

            Divider()

            ProcessTreeView(store: store, coordinator: coordinator, query: query)
        }
        .onAppear {
            let l = SamplerLoop(store: store, source: LibprocSource())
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
