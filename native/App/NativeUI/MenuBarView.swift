import SwiftUI
import AppKit
import DeepCleanCore

// Thanh menu bản native: số liệu máy, nút quét và các lối tắt.

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = SystemSnapshot.read()
    @Published private(set) var health: DiskHealth?
    /// CPU, nhiệt độ và quạt; lần đọc đầu chưa có mức dùng CPU (cần hai lần đọc).
    @Published private(set) var sensors = SensorSnapshot()
    private let sensorReader = SensorReader()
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
    func refresh() { snapshot = SystemSnapshot.read(); sensors = sensorReader.read() }
}

/// Biểu tượng trên thanh menu: đổi sang dạng đặc khi đang quét.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var network: NetworkModel
    var body: some View {
        Image(nsImage: MenuBarStatus.image(icon: MenuBarStatus.symbol(model.scanning ? "sparkle.magnifyingglass" : "magnifyingglass"),
                                           network: network))
    }
}

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var monitor = SystemMonitor()
    @StateObject private var drives = ExternalDrivesMonitor()
    @Environment(\.openWindow) private var openWindow
    // Đóng panel của MenuBarExtra: kiểu .window không tự đóng khi bấm vào trong.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle.magnifyingglass").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Deep Clean").font(.headline)
                    Text(model.scanning ? "Đang quét hệ thống…" : "Theo dõi & dọn dẹp Mac")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            SystemSummaryBox(snapshot: monitor.snapshot, health: monitor.health, sensors: monitor.sensors) {
                model.requestedSidebar = .memory
                openMain()
            }

            NetworkBox(network: AppSession.network) {
                model.requestedSidebar = .network
                openMain()
            }

            ExternalDrivesBox(drives: drives)

            if model.scanning {
                VStack(alignment: .leading, spacing: 6) {
                    if let fraction = model.progress.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text("\(model.progress.found) mục · \(bytes(model.progress.measuredBytes))")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Dừng quét", systemImage: "stop.fill") { dismiss(); model.cancelScan() }
                }
            } else {
                if let last = model.history.last {
                    Button {
                        model.show(last)
                        model.requestedSidebar = .smartScan
                        openMain()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Lần quét gần nhất").font(.callout)
                                Text(last.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(bytes(last.total)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy)
                }
                Button {
                    model.scan()
                    model.requestedSidebar = .smartScan
                    openMain()
                } label: {
                    Label("Quét máy Mac", systemImage: "sparkle.magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
            }

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                MenuBarRow(title: "Mở Deep Clean", systemImage: "macwindow", action: openMain)
                MenuBarRow(title: "Cài đặt…", systemImage: "gearshape", shortcut: "⌘,") {
                    model.requestedSidebar = .settings
                    openMain()
                }
                MenuBarRow(title: "Thoát Deep Clean", systemImage: "power", shortcut: "⌘Q") {
                    dismiss()
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { monitor.start(); drives.start() }
        .onDisappear { monitor.stop(); drives.stop() }
    }

    private func openMain() {
        dismiss()
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Các ổ gắn ngoài đang cắm: dung lượng, cổng, định dạng; mở trong Finder hoặc đẩy ra.
private struct ExternalDrivesBox: View {
    @ObservedObject var drives: ExternalDrivesMonitor

    var body: some View {
        GroupBox("Ổ gắn ngoài") {
            VStack(alignment: .leading, spacing: 10) {
                if drives.volumes.isEmpty {
                    Label("Chưa cắm ổ nào", systemImage: "externaldrive.badge.xmark")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(drives.volumes) { volume in
                        ExternalDriveRow(volume: volume, ejecting: drives.ejecting.contains(volume.id),
                                         reveal: { drives.reveal(volume) }, eject: { drives.eject(volume) })
                    }
                }
                if let error = drives.ejectError {
                    Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct ExternalDriveRow: View {
    let volume: ExternalVolume
    let ejecting: Bool
    let reveal: () -> Void
    let eject: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: volume.isSDCard ? "sdcard" : "externaldrive")
                .foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Button(volume.name, action: reveal)
                        .buttonStyle(.plain).lineLimit(1).truncationMode(.middle)
                        .help("Mở trong Finder")
                    Spacer()
                    Text("\(bytes(volume.available)) trống / \(bytes(volume.total))")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                ProgressView(value: volume.usedFraction)
                    .tint(volume.usedFraction > 0.9 ? .orange : nil)
                if !volume.detail.isEmpty {
                    Text(volume.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            if volume.ejectable {
                if ejecting {
                    ProgressView().controlSize(.small).frame(width: 18)
                } else {
                    Button(action: eject) { Image(systemName: "eject.fill") }
                        .buttonStyle(.borderless).help("Đẩy “\(volume.name)” ra")
                }
            }
        }
    }
}

private struct MenuBarRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).frame(width: 18)
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut).font(.callout).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(hovered ? Color.primary.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
