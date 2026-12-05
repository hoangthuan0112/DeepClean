import SwiftUI
import AppKit
import Darwin
import DeepCleanCore
import PhotonixUI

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

    @Environment(\.colorTokens) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection
            DiskWidget(disk: monitor.snapshot.disk, health: monitor.health)
            MemoryWidget(snapshot: monitor.snapshot)
            scanSection
            footerSection
        }
        .padding(14)
        .frame(width: 332)
        .modifier(PageBackground())
        .deepCleanTheme()
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            // Logo: cùng minh hoạ waterDrop với cửa sổ chính và app icon.
            Group {
                if model.scanning {
                    PhxIconView(.searchOutline, size: 18, color: colors.foregroundBrandPrimary)
                } else {
                    PhxIllustrationView(.search, tone: .accent, size: 26, title: "Deep Clean")
                }
            }
                .frame(width: 30, height: 30)
                .background(colors.surfaceNeutralSecondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                PhxText("Deep Clean", variant: .titleSm)
                PhxText(model.scanning ? "Đang quét hệ thống…" : "Theo dõi & dọn dẹp Mac", variant: .bodySm, color: .secondary)
            }

            Spacer()

            if let disk = monitor.snapshot.disk, disk.usedFraction >= 0.9 {
                StatusBadge(text: "Ổ đĩa đầy", tone: .danger)
            } else if model.scanning {
                StatusBadge(text: "Đang quét", tone: .info)
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    @ViewBuilder private var scanSection: some View {
        if model.scanning {
            WidgetCard(size: .compact) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        HStack(spacing: 8) {
                            PhxSpinner(size: .small)
                            PhxText("Đang quét…", variant: .titleSm)
                        }
                        Spacer()
                        PhxButton("Dừng", variant: .secondary, size: .xsmall, leadingIcon: .stopFilled) { model.cancelScan() }
                    }
                    PhxProgress(size: .small, value: model.progress.fraction.map { $0 * 100 })
                    HStack {
                        PhxText("\(model.progress.found) mục", variant: .bodySm, color: .secondary)
                        Spacer()
                        PhxText(bytes(model.progress.measuredBytes), variant: .bodySm, color: .secondary)
                    }
                    .monospacedDigit()
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let last = model.history.last {
                    LastScanWidget(last: last, busy: model.busy) { model.show(); openMain() }
                }

                PhxButton("Quét máy Mac", variant: .brand, size: .small, shape: .pill,
                          isFullWidth: true, leadingIcon: .searchOutline) { model.scan(); openMain() }
                    .disabled(model.busy)
            }
        }
    }

    private var footerSection: some View {
        VStack(spacing: 2) {
            PhxDivider().padding(.bottom, 2)
            MenuActionRow(title: "Mở Deep Clean", icon: .appWindowOutline) {
                openMain()
            }
            MenuActionRow(title: "Cài đặt…", icon: .settingsOutline, shortcut: "⌘,") {
                model.requestedSidebar = .settings
                openMain()
            }
            MenuActionRow(title: "Thoát Deep Clean", icon: .powerOutline, shortcut: "⌘Q") {
                NSApp.terminate(nil)
            }
        }
    }

    private func openMain() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MenuActionRow: View {
    let title: String
    let icon: PhxIcon
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorTokens) private var colors

    var body: some View {
        HStack(spacing: 10) {
            PhxIconView(icon, size: 16, color: colors.foregroundNeutralSecondary)
            PhxText(title, variant: .labelLg)
            Spacer()
            if let shortcut { PhxText(shortcut, variant: .bodySm, color: .secondary) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? colors.surfaceNeutralSecondary : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}
