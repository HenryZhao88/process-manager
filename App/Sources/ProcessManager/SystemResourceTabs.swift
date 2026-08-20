import SwiftUI

struct SystemResourceTabs: View {
    let metrics: SystemMetricsStore

    var body: some View {
        HStack(spacing: 8) {
            ResourceTab(
                title: "CPU",
                systemImage: "cpu",
                percent: metrics.cpuPercent,
                detail: metrics.cpuPercent == nil ? "Sampling…" : "Total usage",
                color: .blue
            )
            ResourceTab(
                title: "GPU",
                systemImage: "rectangle.3.group",
                percent: metrics.gpuPercent,
                detail: metrics.gpuPercent == nil ? "Unavailable" : "Total usage",
                color: .purple
            )
            ResourceTab(
                title: "Memory",
                systemImage: "memorychip",
                percent: metrics.memoryPercent,
                detail: memoryDetail,
                color: .green
            )
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    private var memoryDetail: String {
        guard metrics.memoryTotalBytes > 0 else { return "Unavailable" }
        let used = ByteCountFormatter.string(
            fromByteCount: Int64(metrics.memoryUsedBytes), countStyle: .memory
        )
        let total = ByteCountFormatter.string(
            fromByteCount: Int64(metrics.memoryTotalBytes), countStyle: .memory
        )
        return "\(used) of \(total)"
    }
}

private struct ResourceTab: View {
    let title: String
    let systemImage: String
    let percent: Double?
    let detail: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                Spacer()
                Text(percent.map { String(format: "%.0f%%", $0) } ?? "—")
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                    .monospacedDigit()
            }
            ProgressView(value: percent ?? 0, total: 100)
                .tint(color)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(color.opacity(0.25), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(percent.map { String(format: "%.0f percent", $0) } ?? detail)")
    }
}
