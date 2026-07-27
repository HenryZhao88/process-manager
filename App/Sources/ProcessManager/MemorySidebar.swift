import SwiftUI
import ProcessCore

struct MemorySidebar: View {
    @Bindable var session: MemorySession
    let store: ProcessStore
    @State private var value = ""
    @State private var limitText = "1000000"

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

            if session.attachedPID != nil {
                Divider()
                scanControls
            }
            Spacer()
        }
        .padding(10)
    }

    private var scanControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Type", selection: $session.valueType) {
                ForEach(MemValueType.allCases, id: \.self) { t in
                    Text(t.label).tag(t)
                }
            }

            HStack {
                TextField("Value", text: $value)
                Button("First Scan") { Task { await session.firstScan(value: value) } }
                    .disabled(session.status == .scanning)
            }

            Divider()

            Picker("Op", selection: $session.op) {
                ForEach(ScanOp.allCases, id: \.self) { o in
                    if session.valueType.isNumeric || (o != .increased && o != .decreased) {
                        Text(o.rawValue).tag(o)
                    }
                }
            }
            Button("Next Scan") { Task { await session.nextScan(value: session.op == .exact ? value : nil) } }
                .disabled(session.status == .scanning || (!session.valueType.isNumeric && (session.op == .increased || session.op == .decreased)))

            Divider()

            Toggle("Limit result set", isOn: $session.limitEnabled)
            if session.limitEnabled {
                TextField("Limit", text: $limitText)
                    .onChange(of: limitText) { _, newValue in
                        if let n = Int(newValue) { session.limit = n }
                    }
            }

            Divider()

            Text("\(session.resultCount) results" + (session.capped ? " (capped — may miss target)" : ""))
                .font(.caption)
        }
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
