import SwiftUI
import AppKit
import Darwin
import DeepCleanCore
import PhotonixUI

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = SystemSnapshot.read()
    @Published private(set) var health: DiskHealth?
    /// Mức dùng RAM của ~1 phút gần nhất, cho đường micro-viz của widget Bộ nhớ.
    @Published private(set) var memoryHistory: [Double] = []
    /// Swap đã dùng (byte) cùng khoảng thời gian, cho ô Swap.
    @Published private(set) var swapHistory: [Double] = []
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
    func refresh() {
        snapshot = SystemSnapshot.read()
        memoryHistory = Array((memoryHistory + [snapshot.memoryFraction]).suffix(20))
        swapHistory = Array((swapHistory + [Double(snapshot.swapUsed)]).suffix(20))
    }
}

// MARK: - Thanh menu

/// Biểu tượng trên thanh menu: đổi sang dạng động khi đang quét.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        // Icon SearchOutline/SearchFilled của Photonix, dạng template (xem PhotonixSearchArt).
        Image(nsImage: PhotonixSearchArt.menuBarImage(filled: model.scanning))
    }
}

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var monitor = SystemMonitor()
    @Environment(\.openWindow) private var openWindow
    // Đóng panel của MenuBarExtra: kiểu .window không tự đóng khi bấm vào trong.
    @Environment(\.dismiss) private var dismiss

    @Environment(\.colorTokens) private var colors

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                headerSection
                DiskWidget(disk: monitor.snapshot.disk, health: monitor.health)
                // Bộ nhớ và Swap là hai ô hero nhỏ có biểu đồ, cạnh nhau để popover vừa màn hình laptop.
                HStack(spacing: 8) {
                    SmallHeroTile.ram(monitor.snapshot, history: monitor.memoryHistory)
                    SmallHeroTile.swap(monitor.snapshot, history: monitor.swapHistory)
                }
                scanSection
            }
            .padding(14)
            // PhxListItem đã có lề trong 16pt: danh sách chạy sát mép popover, không thêm lề.
            footerSection
        }
        // Thẻ hero giãn theo chiều cao; trong popover chỉ lấy đúng chiều cao nội dung.
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 332)
        .modifier(PageBackground())
        .deepCleanTheme()
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            // Logo: chỉ minh hoạ search của Photonix, không nền hay bo góc.
            PhxIllustrationView(.search, tone: .accent, size: 36, title: "Deep Clean")

            // Cùng cỡ chữ với tiêu đề/chú thích của widget hero bên dưới (titleMd / bodyMd).
            // Trạng thái ổ đầy và đang quét đã có trên widget, nên dòng này không lặp lại badge.
            VStack(alignment: .leading, spacing: 2) {
                PhxText("Deep Clean", variant: .titleMd)
                PhxText(model.scanning ? "Đang quét hệ thống…" : "Theo dõi & dọn dẹp Mac", variant: .bodyMd, color: .secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    @ViewBuilder private var scanSection: some View {
        if model.scanning {
            let found = bytes(model.progress.measuredBytes)
            HeroWidget(gridSize: nil) {
                PhxWidgetHero(title: "Đang quét…", caption: "\(model.progress.found) mục · \(found)",
                              value: model.progress.fraction.map { String(Int(($0 * 100).rounded())) } ?? "\(model.progress.found)",
                              unit: model.progress.fraction == nil ? "mục" : "%", icon: .searchOutline)
                    .trailing {
                        PhxButton("Dừng", variant: .secondary, size: .xsmall, leadingIcon: .stopFilled) { dismiss(); model.cancelScan() }
                    }
                    .visual { PhxSpinner(size: .small) }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !model.history.isEmpty {
                    LastScanWidget(history: model.history, busy: model.busy) { model.show(); openMain() }
                }

                PhxButton("Quét máy Mac", variant: .brand, size: .small, shape: .pill,
                          isFullWidth: true, leadingIcon: .searchOutline) { model.scan(); openMain() }
                    .disabled(model.busy)
            }
        }
    }

    private var footerSection: some View {
        VStack(spacing: 0) {
            PhxDivider()
            PhxList {
                PhxListItem("Mở Deep Clean", leading: .icon(.appWindowOutline)) { openMain() }
                PhxListItem("Cài đặt…", leading: .icon(.settingsOutline), trailing: .text("⌘,", variant: .bodySm)) {
                    model.requestedSidebar = .settings
                    openMain()
                }
                PhxListItem("Thoát Deep Clean", leading: .icon(.powerOutline), trailing: .text("⌘Q", variant: .bodySm)) {
                    dismiss()
                    NSApp.terminate(nil)
                }
            }
            .padding(.vertical, 6)
        }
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
