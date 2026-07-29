import SwiftUI
import Foundation
import AppKit
import ProcessCore

/// Inspector shown below the tree for the selected process: surfaces the data
/// already collected (path, parent, start time, threads, owner, attachability)
/// plus quick actions.
struct ProcessDetailPanel: View {
    let node: ProcNode
    let store: ProcessStore
    let coordinator: KillCoordinator
    @Bindable var session: MemorySession
    @Binding var showSidebar: Bool

    private var snap: ProcSnapshot { node.snapshot }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Circle().fill(snap.attachable ? .green : Color.secondary.opacity(0.3))
                        .frame(width: 8, height: 8)
                    Text(snap.name).font(.headline)
                    Text("(pid \(snap.pid))").foregroundStyle(.secondary)
                    Spacer()
                }

                row("Path", snap.path.isEmpty ? "—" : snap.path)
                row("Parent", parentText)
                row("Started", startedText)
                row("Threads", snap.taskInfoValid ? "\(snap.threadCount)" : "—")
                row("CPU", snap.taskInfoValid ? String(format: "%.1f%%", store.cpuPercent(for: snap.id)) : "—")
                row("Memory", snap.taskInfoValid
                    ? ByteCountFormatter.string(fromByteCount: Int64(snap.residentBytes), countStyle: .memory)
                    : "—")
                row("Owner", ownerText)
                row("Attach", attachabilityReason(flags: snap.codeSignFlags, attachable: snap.attachable))

                Divider().padding(.vertical, 2)

                HStack(spacing: 8) {
                    Button("Open File Location") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: snap.path)])
                    }.disabled(snap.path.isEmpty)
                    Button("Inspect Memory") {
                        showSidebar = true
                        session.attach(pid: snap.pid, name: snap.name) { pid in
                            MemoryClient(channel: try PipeChannel(pid: pid))
                        }
                    }
                    Spacer()
                    Button("Terminate") { Task { await coordinator.kill(snap, signal: .term) } }
                    Button("Kill") { Task { await coordinator.kill(snap, signal: .kill) } }
                        .foregroundStyle(.red)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).frame(width: 70, alignment: .trailing).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
                .font(.system(.body, design: label == "Path" ? .monospaced : .default))
        }
        .font(.callout)
    }

    private var parentText: String {
        if let p = store.node(pid: snap.ppid) { return "\(p.snapshot.name) (pid \(snap.ppid))" }
        return snap.ppid == 0 ? "—" : "pid \(snap.ppid)"
    }

    private var startedText: String {
        guard snap.startTime > 0 else { return "—" }
        let d = Date(timeIntervalSince1970: snap.startTime)
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .medium
        return f.string(from: d)
    }

    private var ownerText: String {
        if snap.uid == 0 { return "root (0)" }
        if let pw = getpwuid(snap.uid) { return "\(String(cString: pw.pointee.pw_name)) (\(snap.uid))" }
        return "uid \(snap.uid)"
    }
}
