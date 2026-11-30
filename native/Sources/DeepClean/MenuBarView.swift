import SwiftUI
import AppKit
import Darwin
import DeepCleanCore

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = SystemSnapshot.read()
    @Published private(set) var health: DiskHealth?
    private var timer: Timer?

    /// Chỉ làm mới khi popover đang mở để không tốn pin.
    func start() {
        refresh()
        Task {
            let value = await Task.detached(priority: .utility) { DiskHealth.read() }.value
            health = value
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
    func stop() { timer?.invalidate(); timer = nil }
    func refresh() { snapshot = SystemSnapshot.read() }
}

/// Bộ nhớ hiển thị theo cách Activity Monitor (1 GB = 1024 MB), bất kể cài đặt đơn vị ổ đĩa.
private func memory(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .memory) }

// MARK: - Thanh menu

/// Biểu tượng trên thanh menu: đổi sang dạng động khi đang quét.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Image(systemName: model.scanning ? "magnifyingglass.circle.fill" : "sparkle.magnifyingglass")
    }
}

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var monitor = SystemMonitor()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Deep Clean").font(.headline)
            diskSection
            Divider()
            memorySection
            Divider()
            scanSection
            Divider()
            HStack {
                Button("Mở Deep Clean") { openMain() }
                Spacer()
                Button { model.requestedSidebar = .settings; openMain() } label: { Image(systemName: "gearshape") }
                    .help("Cài đặt… (⌘,)")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .help("Thoát Deep Clean")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    private var diskSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let disk = monitor.snapshot.disk {
                Metric(title: "Ổ đĩa · \(disk.name)", symbol: "internaldrive",
                       value: disk.usedFraction.formatted(.percent.precision(.fractionLength(0))),
                       detail: "Còn trống \(bytes(disk.available)) / \(bytes(disk.total))",
                       fraction: disk.usedFraction, warn: 0.8, critical: 0.9)
            }
            HStack(spacing: 6) {
                let health = monitor.health
                Image(systemName: healthSymbol(health?.status))
                    .foregroundStyle(health?.status == .verified ? Color.green : health?.status == .failing ? Color.red : Color.secondary)
                Text("Sức khỏe ổ: ").foregroundStyle(.secondary) + Text(health?.title ?? "Đang kiểm tra…")
                Spacer()
                if let model = health?.model {
                    Text(model).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
            }
            .font(.callout)
            .help("Trạng thái SMART do macOS theo dõi (diskutil). \"Tốt\" nghĩa là ổ không báo lỗi phần cứng.")
        }
    }

    private var memorySection: some View {
        let s = monitor.snapshot
        return VStack(alignment: .leading, spacing: 8) {
            Metric(title: "Bộ nhớ", symbol: "memorychip",
                   value: s.memoryFraction.formatted(.percent.precision(.fractionLength(0))),
                   detail: "\(memory(s.memoryUsed)) / \(memory(s.memoryTotal)) · nén \(memory(s.compressed))",
                   fraction: s.memoryFraction, warn: 0.85, critical: 0.95,
                   badge: s.pressure >= 4 ? ("Áp lực cao", .red) : s.pressure >= 2 ? ("Áp lực vừa", .orange) : ("Áp lực thấp", .green))
            Metric(title: "Swap", symbol: "arrow.left.arrow.right",
                   value: s.swapTotal > 0 ? memory(s.swapUsed) : "Không dùng",
                   detail: s.swapTotal > 0 ? "\(s.swapFraction.formatted(.percent.precision(.fractionLength(0)))) so với RAM · macOS đã cấp \(memory(s.swapTotal)) trên ổ đĩa"
                                           : "macOS chưa phải ghi bộ nhớ ra ổ đĩa",
                   fraction: s.swapFraction, warn: 0.25, critical: 0.5)
        }
    }

    @ViewBuilder private var scanSection: some View {
        if model.scanning {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Đang quét…").font(.callout.weight(.medium))
                    Spacer()
                    Button("Dừng") { model.cancelScan() }.controlSize(.small)
                }
                if let fraction = model.progress.fraction { ProgressView(value: fraction) }
                else { ProgressView().progressViewStyle(.linear) }
                Text("\(model.progress.found) mục · \(bytes(model.progress.measuredBytes))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let last = model.history.last {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Lần quét gần nhất").font(.caption).foregroundStyle(.secondary)
                            Text("\(bytes(last.total)) · \(last.items.count) mục").monospacedDigit()
                        }
                        Spacer()
                        Button("Xem") { model.show(); openMain() }.controlSize(.small).disabled(model.busy)
                    }
                }
                Button { model.scan(); openMain() } label: {
                    Label("Quét máy Mac", systemImage: "magnifyingglass").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.busy)
            }
        }
    }

    private func healthSymbol(_ status: DiskHealth.Status?) -> String {
        switch status {
        case .verified: return "checkmark.seal.fill"
        case .failing: return "exclamationmark.triangle.fill"
        case .unsupported, .unknown: return "minus.circle"
        case nil: return "questionmark.circle"
        }
    }
    private func openMain() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// Một chỉ số: tiêu đề, giá trị lớn, thanh mức dùng và dòng chi tiết.
private struct Metric: View {
    let title: String
    let symbol: String
    let value: String
    let detail: String
    let fraction: Double
    let warn: Double
    let critical: Double
    var badge: (String, Color)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16)
                Text(title).lineLimit(1)
                if let badge {
                    Text(badge.0).font(.caption2.weight(.medium)).foregroundStyle(badge.1)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(badge.1.opacity(0.15), in: Capsule())
                }
                Spacer()
                Text(value).font(.callout.weight(.semibold)).monospacedDigit()
            }
            Gauge(value: fraction) { EmptyView() }
                .gaugeStyle(.linearCapacity)
                .tint(fraction >= critical ? Color.red : fraction >= warn ? Color.orange : Color.accentColor)
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
    }
}
