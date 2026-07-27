import SwiftUI
import ProcessCore

struct MemorySidebar: View {
    @Bindable var session: MemorySession
    let store: ProcessStore
    @State private var value = ""
    @State private var limitText = "1000000"
    @State private var selectedAddresses = Set<UInt64>()
    @State private var pageOffset = 0
    @State private var editValue = ""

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
                Divider()
                resultsList
                Divider()
                editControls
                if !session.frozen.isEmpty {
                    Divider()
                    frozenList
                }
            }
            Spacer()
        }
        .padding(10)
        .onChange(of: session.valueType) { selectedAddresses = []; editValue = "" }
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
                Button("First Scan") {
                    Task { await session.firstScan(value: value); pageOffset = 0 }
                    selectedAddresses = []; editValue = ""
                }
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
            Button("Next Scan") {
                Task { await session.nextScan(value: session.op == .exact ? value : nil); pageOffset = 0 }
                selectedAddresses = []; editValue = ""
            }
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

    private var resultsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            List(session.resultPage, selection: $selectedAddresses) { result in
                HStack {
                    Text(String(format: "0x%llx", result.address))
                        .font(.system(.body, design: .monospaced))
                    Spacer()
                    Text(result.value)
                }
                .tag(result.address)
            }
            .frame(minHeight: 150, maxHeight: 300)
            .onChange(of: selectedAddresses) { _, newValue in
                if newValue.count == 1, let a = newValue.first {
                    editValue = session.resultPage.first(where: { $0.address == a })?.value ?? ""
                }
            }

            HStack {
                // Selects the loaded page (results are paged; narrow first for the full set).
                Button("Select All") { selectedAddresses = Set(session.resultPage.map(\.address)) }
                    .keyboardShortcut("a", modifiers: .command)
                    .disabled(session.resultPage.isEmpty)
                Button("Prev") { changePage(by: -200) }
                    .disabled(pageOffset <= 0)
                Text(pageLabel)
                    .font(.caption)
                Button("Next") { changePage(by: 200) }
                    .disabled(pageOffset + 200 >= session.resultCount)
            }
        }
    }

    private var pageLabel: String {
        guard session.resultCount > 0 else { return "0 results" }
        let upper = min(pageOffset + session.resultPage.count, session.resultCount)
        return "showing \(pageOffset + 1)–\(upper) of \(session.resultCount)"
    }

    private func changePage(by delta: Int) {
        let newOffset = max(0, min(pageOffset + delta, max(0, session.resultCount - 1)))
        pageOffset = newOffset
        Task { await session.loadPage(offset: pageOffset) }
    }

    private var editControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selectedAddresses.isEmpty {
                Text("Select a result to edit (⌘A selects all)").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(selectedAddresses.count == 1
                     ? "Selected: " + String(format: "0x%llx", selectedAddresses.first!)
                     : "\(selectedAddresses.count) selected")
                    .font(.caption)
                HStack {
                    TextField("Value", text: $editValue)
                    Button(selectedAddresses.count > 1 ? "Write all" : "Write") {
                        let addrs = Array(selectedAddresses)
                        Task { await session.writeAll(addresses: addrs, value: editValue); pageOffset = 0 }
                    }
                    Button(selectedAddresses.count > 1 ? "Freeze all" : "Freeze") {
                        let addrs = Array(selectedAddresses)
                        Task { await session.freezeAll(addresses: addrs, value: editValue) }
                    }
                }
            }
        }
    }

    private var frozenList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Frozen").font(.caption).bold()
            ForEach(session.frozen.sorted(by: { $0.key < $1.key }), id: \.key) { address, frozenValue in
                HStack {
                    Text(String(format: "0x%llx", address))
                        .font(.system(.caption, design: .monospaced))
                    Text(frozenValue).font(.caption)
                    Spacer()
                    Button("Unfreeze") {
                        Task { await session.toggleFreeze(address: address, value: frozenValue) }
                    }
                }
            }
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
