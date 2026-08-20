import SwiftUI
import Foundation
import AppKit
import ProcessCore

/// Live, color-coded process tree with per-process columns and a right-click
/// terminate/kill menu. Filters via the pure `filterTree` when a query is set.
struct ProcessTreeView: View {
    let store: ProcessStore
    let coordinator: KillCoordinator
    let query: String
    var attachableOnly: Bool = false

    private var visibleTree: [ProcNode] {
        let base = attachableOnly ? filterNodes(store.tree) { $0.attachable } : store.tree
        return filterTree(base, query: query)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List(visibleTree, children: \.childrenOrNil,
                 selection: Binding(get: { store.selected }, set: { store.selected = $0 })) { node in
                ProcessRow(node: node,
                           cpu: store.cpuPercent(for: node.id),
                           state: store.state(for: node.id),
                           coordinator: coordinator)
                    .id(node.id)
            }
            .listStyle(.inset)
            .font(.system(.body, design: .monospaced))
            .onKeyPress(characters: .letters, phases: .down) { press in
                guard store.selected != nil,
                      press.modifiers.isDisjoint(with: [.command, .control, .option]),
                      let match = firstProcessID(startingWith: press.characters,
                                                 in: visibleTree)
                else { return .ignored }

                store.selected = match
                withAnimation {
                    proxy.scrollTo(match, anchor: .center)
                }
                return .handled
            }
        }
    }
}

/// Returns the first main-list process whose name starts with `characters`,
/// ignoring case and diacritics. The process tree normally has launchd as its
/// sole root, so its direct children are the main rows; deeper descendants are
/// subprocesses that users can reach by expanding a row or using search.
func firstProcessID(startingWith characters: String, in nodes: [ProcNode]) -> ProcID? {
    guard !characters.isEmpty else { return nil }

    func matches(_ node: ProcNode) -> Bool {
        node.snapshot.name.range(of: characters,
                                 options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
    }

    for root in nodes {
        if matches(root) { return root.id }
        if root.snapshot.pid == 1,
           let match = root.children.first(where: matches) {
            return match.id
        }
    }
    return nil
}

private extension ProcNode {
    /// `List(children:)` needs `nil` (not an empty array) to hide the disclosure
    /// triangle for leaf processes.
    var childrenOrNil: [ProcNode]? { children.isEmpty ? nil : children }
}

struct ProcessRow: View {
    let node: ProcNode
    let cpu: Double
    let state: ProcState
    let coordinator: KillCoordinator

    private var snap: ProcSnapshot { node.snapshot }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(snap.attachable ? Color.green : Color.secondary.opacity(0.25))
                .frame(width: 7, height: 7)
                .help(snap.attachable
                      ? "Attachable — the memory editor can attach (SIP on)"
                      : "Not attachable — hardened/Apple binary; needs SIP off")
            Text("\(snap.pid)")
                .frame(width: 64, alignment: .trailing)
                .foregroundStyle(.secondary)
            Text(snap.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
            Text(snap.taskInfoValid ? String(format: "%.1f%%", cpu) : "—")
                .frame(width: 64, alignment: .trailing)
            Text(snap.taskInfoValid ? memoryString(snap.residentBytes) : "—")
                .frame(width: 90, alignment: .trailing)
            Text(snap.uid == 0 ? "root" : "\(snap.uid)")
                .frame(width: 64, alignment: .leading)
                .foregroundStyle(.secondary)
        }
        .listRowBackground(rowColor)
        .contextMenu {
            Button("Open File Location") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: snap.path)])
            }
            .disabled(snap.path.isEmpty)
            if !snap.path.isEmpty {
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snap.path, forType: .string)
                }
            }
            Divider()
            Button("Terminate (SIGTERM)") {
                Task { await coordinator.kill(snap, signal: .term) }
            }
            Button("Kill (SIGKILL)", role: .destructive) {
                Task { await coordinator.kill(snap, signal: .kill) }
            }
        }
    }

    /// Process Hacker-style highlighting: green flash for new processes, red for
    /// exiting, a subtle tint for root-owned processes otherwise.
    private var rowColor: Color? {
        switch state {
        case .new:    return Color.green.opacity(0.25)
        case .dying:  return Color.red.opacity(0.28)
        case .steady: return snap.uid == 0 ? Color.orange.opacity(0.08) : nil
        }
    }

    private func memoryString(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}
