import SwiftUI
import ProcessCore

struct MemorySidebar: View {
    @Bindable var session: MemorySession
    let store: ProcessStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memory").font(.headline)
            if let pid = session.attachedPID {
                Text("Attached: \(session.processName) (\(pid))").font(.caption)
                Button("Detach") { session.detach() }
            } else {
                Button("Attach to selected") { attachSelected() }
                    .disabled(store.selected == nil)
            }
            if let err = session.errorMessage { Text(err).font(.caption).foregroundStyle(.red) }
            Spacer()
        }
        .padding(10)
    }

    private func attachSelected() {
        guard let id = store.selected,
              let node = findNode(store.tree, id) else { return }
        session.attach(pid: id.pid, name: node.snapshot.name) { pid in
            MemoryClient(channel: try PipeChannel(pid: pid))
        }
    }
    private func findNode(_ nodes: [ProcNode], _ id: ProcID) -> ProcNode? {
        for n in nodes { if n.id == id { return n }; if let f = findNode(n.children, id) { return f } }
        return nil
    }
}
