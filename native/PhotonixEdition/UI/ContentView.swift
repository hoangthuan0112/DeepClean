import SwiftUI
import AppKit
import ServiceManagement
import DeepCleanCore
import PhotonixUI

// Toàn bộ giao diện cửa sổ chính dựng bằng component Photonix: ngăn điều hướng
// (PhxNavigationDrawer), đầu trang (PhxPageHeader), bảng (PhxDataTable), danh sách,
// thẻ, nút, switch, dropdown, hộp thoại. Chỉ cửa sổ và menu ứng dụng là của macOS.

// MARK: - Navigation

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case smartScan, applications, history, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .smartScan: return "Smart Scan"
        case .applications: return "Ứng dụng"
        case .history: return "Lịch sử quét"
        case .settings: return "Cài đặt"
        }
    }
    var icon: PhxIcon {
        switch self {
        case .smartScan: return .sparklesOutline
        case .applications: return .appsOutline
        case .history: return .historyOutline
        case .settings: return .settingsOutline
        }
    }
}

/// Trang con của Smart Scan: danh sách kết quả theo phạm vi (nil = mọi phạm vi).
enum ScanRoute: Hashable {
    case results(Scope?)
}

enum ResultFilter: String, CaseIterable, Identifiable {
    case all, safe, review, skipped
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "Tất cả"
        case .safe: return "Có thể tạo lại"
        case .review: return "Cần xem lại"
        case .skipped: return "Đã bỏ qua"
        }
    }
}

extension Scope {
    var summary: String {
        switch self {
        case .global: return "Xcode · npm · pip · trình biên dịch"
        case .installed: return "Homebrew · Node.js · Python"
        case .project: return "node_modules · .next · build · target"
        }
    }
    var icon: PhxIcon {
        switch self {
        case .global: return .hardDriveOutline
        case .installed: return .databaseOutline
        case .project: return .folderOutline
        }
    }
}

extension CleanAction.Kind {
    var title: String {
        switch self {
        case .official: return "Lệnh chính thức"
        case .manual: return "Xóa thư mục"
        case .guide: return "Theo hướng dẫn"
        case .unavailable: return "Chưa hỗ trợ"
        }
    }
}

struct SidebarSelectionKey: FocusedValueKey { typealias Value = Binding<SidebarItem?> }
extension FocusedValues {
    var sidebarSelection: Binding<SidebarItem?>? {
        get { self[SidebarSelectionKey.self] }
        set { self[SidebarSelectionKey.self] = newValue }
    }
}

/// Hành động cho nút trong hộp thoại Photonix (closure phải là `@Sendable`).
func onMain(_ work: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
    { Task { @MainActor in work() } }
}

/// Bản nhận giá trị, cho `PhxListItem(trailing: .toggle)`: hàng của Photonix gọi
/// closure ngay trên main thread khi người dùng chạm, nên assumeIsolated là an toàn.
func onMain<T: Sendable>(_ work: @escaping @MainActor (T) -> Void) -> @Sendable (T) -> Void {
    { value in MainActor.assumeIsolated { work(value) } }
}

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var applications: ApplicationsModel
    @State private var sidebar: SidebarItem? = .smartScan
    @State private var scanPath: [ScanRoute]
    private let previewFocused: String?

    init(previewPage: String? = nil, catalog: ApplicationsModel? = nil, previewFocused: String? = nil) {
        applications = catalog ?? AppSession.applications
        let page = previewPage ?? ""
        _sidebar = State(initialValue: page == "applications" ? .applications : page == "history" ? .history
                                        : page == "settings" ? .settings : .smartScan)
        _scanPath = State(initialValue: page == "results" || page == "inspector" ? [.results(nil)] : [])
        self.previewFocused = previewFocused
    }

    var body: some View {
        HStack(spacing: 0) {
            // PhxNavigationDrawer tự vẽ viền phải (border-xs); không thêm divider ở đây.
            DrawerView(sidebar: $sidebar, marked: model.selected.count, chosenApps: applications.chosen.count)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(PageBackground())
        .deepCleanTheme()
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: model.requestedSidebar, initial: true) { _, item in
            guard let item else { return }
            sidebar = item; model.requestedSidebar = nil
        }
        .focusedSceneValue(\.sidebarSelection, $sidebar)
        .phxConfirmErrorDialog(isPresented: Binding(get: { model.error != nil && model.plan == nil },
                                                    set: { if !$0 { model.error = nil } }),
                               title: "Đã xảy ra lỗi", description: model.error,
                               actions: [PhxDialogAction("OK", variant: .primary, action: onMain { [model] in model.error = nil })])
        .sheet(item: $model.plan) { plan in
            ScriptPreview(plan: plan).environmentObject(model)
                .interactiveDismissDisabled(model.running)
        }
        .onChange(of: model.latest?.id) { _, id in if id == nil { scanPath = [] } }
        .task {
            // Kiểm thử điều hướng thật trong cửa sổ: --ui-test-navigation mở kết quả rồi đẩy vào danh sách chi tiết.
            guard ProcessInfo.processInfo.arguments.contains("--ui-test-navigation") else { return }
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "UI test")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            NSApp.activate()
            try? await Task.sleep(for: .seconds(1)); model.show()
            for scope in [Scope.global, nil, .project] {
                try? await Task.sleep(for: .seconds(1)); scanPath = [.results(scope)]
                try? await Task.sleep(for: .seconds(1)); scanPath = []
            }
            try? await Task.sleep(for: .seconds(1)); model.resetScan()
            try? await Task.sleep(for: .seconds(1)); sidebar = .applications
            try? await Task.sleep(for: .seconds(1)); model.requestedSidebar = .settings
            try? await Task.sleep(for: .seconds(1))
            guard sidebar == .settings else { print("FAIL: settings request was not routed"); exit(1) }
            sidebar = .history
            try? await Task.sleep(for: .seconds(1)); sidebar = .smartScan
            try? await Task.sleep(for: .seconds(1))
            print("PASS: UI navigation test finished without crashing"); exit(0)
        }
    }

    @ViewBuilder private var detail: some View {
        switch sidebar ?? .smartScan {
        case .smartScan:
            if case .results(let scope)? = scanPath.last, model.latest != nil, !model.scanning {
                ResultsView(initialScope: scope, initialFocus: previewFocused, back: { scanPath = [] })
                    .id(scope)
            } else {
                SmartScanRoot(openResults: { scanPath = [.results($0)] })
            }
        case .applications:
            ApplicationsView(catalog: applications)
        case .history:
            HistoryView(openSmartScan: { sidebar = .smartScan; scanPath = [] })
        case .settings:
            SettingsView()
        }
    }
}

/// Nền trang theo token Photonix.
struct PageBackground: ViewModifier {
    func body(content: Content) -> some View { content.background(BackgroundFill()) }
    private struct BackgroundFill: View {
        @Environment(\.colorTokens) private var colors
        var body: some View { colors.surfaceNeutralPrimary.ignoresSafeArea() }
    }
}

/// Ngăn điều hướng bên trái: PhxNavigationDrawer với các nhóm như sidebar cũ.
private struct DrawerView: View {
    @Binding var sidebar: SidebarItem?
    let marked: Int
    let chosenApps: Int
    @Environment(\.colorTokens) private var colors

    var body: some View {
        PhxNavigationDrawer(width: 232, header: {
            HStack(spacing: 10) {
                // Logo: minh hoạ search của Photonix, cùng hình với app icon.
                PhxIllustrationView(.search, tone: .accent, size: 36, title: "Deep Clean")
                VStack(alignment: .leading, spacing: 0) {
                    PhxText("Deep Clean", variant: .titleMd)
                    PhxText("Dọn dẹp máy Mac", variant: .bodySm, color: .secondary)
                }
                Spacer(minLength: 0)
            }
            // Chừa chỗ cho nút đóng/thu nhỏ/phóng to của cửa sổ (thanh tiêu đề ẩn).
            .padding(.top, 30)
        }, footer: {
            HStack(spacing: 6) {
                PhxIconView(.shieldCheckOutline, size: 16, color: colors.foregroundNeutralSecondary)
                PhxText("Xử lý cục bộ trên máy", variant: .bodySm, color: .secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }) {
            PhxNavGroup("Dọn dẹp", isCollapsible: false, hideChevron: true) {
                item(.smartScan, badge: marked)
                item(.applications, badge: chosenApps)
            }
            PhxNavGroup("Hoạt động", isCollapsible: false, hideChevron: true) {
                item(.history)
                item(.settings)
            }
        }
    }

    private func item(_ page: SidebarItem, badge: Int = 0) -> some View {
        PhxNavItem(id: page.rawValue, label: page.title, icon: page.icon, badge: badge > 0 ? badge : nil,
                   isSelected: (sidebar ?? .smartScan) == page) { sidebar = page }
    }
}

/// Khung trang: đầu trang Photonix, nội dung, thanh dưới tùy chọn.
struct Page<Actions: View, Content: View, Bottom: View>: View {
    let title: String
    var onBack: (() -> Void)? = nil
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    @ViewBuilder var bottom: Bottom

    init(_ title: String, onBack: (() -> Void)? = nil,
         @ViewBuilder actions: () -> Actions = { EmptyView() },
         @ViewBuilder content: () -> Content,
         @ViewBuilder bottom: () -> Bottom = { EmptyView() }) {
        self.title = title; self.onBack = onBack
        self.actions = actions(); self.content = content(); self.bottom = bottom()
    }

    var body: some View {
        VStack(spacing: 0) {
            PhxPageHeader(title: title, showBackButton: onBack != nil, onBack: { onBack?() },
                          actionsReserveHeight: 40) {
                HStack(spacing: 8) { actions }
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 8)
            .shortcut("[") { onBack?() }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            bottom
        }
    }
}

/// Thanh trạng thái dưới trang: một dòng chữ nhỏ.
struct StatusBar: View {
    let text: String
    var body: some View {
        VStack(spacing: 0) {
            PhxDivider()
            PhxText(text, variant: .bodySm, color: .secondary, truncate: true).monospacedDigit()
                .frame(maxWidth: .infinity).frame(height: 30)
                .padding(.horizontal, 16)
        }
    }
}

/// Thanh hành động dưới trang: tóm tắt bên trái, nút hành động chính bên phải.
struct ActionBar<Actions: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var actions: Actions
    @Environment(\.colorTokens) private var colors
    var body: some View {
        VStack(spacing: 0) {
            PhxDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    PhxText(title, variant: .titleSm, truncate: true).monospacedDigit()
                    if let detail {
                        PhxText(detail, variant: .bodySm, color: .secondary, truncate: true).monospacedDigit()
                    }
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) { actions }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .background(colors.surfaceNeutralSecondary.opacity(0.6))
    }
}

/// Một dòng danh sách tự dựng từ chữ/biểu tượng Photonix (dùng khi cần control tùy ý).
struct RowItem<Leading: View, Trailing: View>: View {
    let title: String
    var detail: String? = nil
    var divider = true
    var onTap: (() -> Void)? = nil
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @State private var hovered = false
    @Environment(\.colorTokens) private var colors
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, detail: String? = nil, divider: Bool = true, onTap: (() -> Void)? = nil,
         @ViewBuilder leading: () -> Leading = { EmptyView() },
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.detail = detail; self.divider = divider; self.onTap = onTap
        self.leading = leading(); self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    PhxText(title, variant: .bodyLg)
                    if let detail { PhxText(detail, variant: .bodySm, color: .secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(hovered && onTap != nil && isEnabled ? colors.surfaceNeutralSecondary : .clear)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onTapGesture { if isEnabled { onTap?() } }
            if divider { PhxDivider().padding(.leading, 16) }
        }
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// Nhãn – giá trị trong thẻ thông tin.
struct InfoRow: View {
    let label: String
    let value: String
    var divider = true
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                PhxText(label, color: .secondary)
                Spacer(minLength: 12)
                PhxText(value, align: .trailing).monospacedDigit()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            if divider { PhxDivider().padding(.leading, 16) }
        }
    }
}

/// Một nhóm cài đặt: tiêu đề nhóm trên danh sách viền, chú thích dưới cùng.
/// Dựng bằng PhxSectionHeader + PhxList để các dòng canh theo đúng spec Photonix
/// (icon 24pt, dòng 48/70pt) thay vì tự xếp HStack.
struct SettingsGroup<Rows: View>: View {
    let title: String?
    var footer: String? = nil
    @ViewBuilder var rows: Rows

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder rows: () -> Rows) {
        self.title = title; self.footer = footer; self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SpaceTokens._2xs) {
            if let title { PhxSectionHeader(title, padded: false) }
            PhxList(variant: .outlined) { rows }
            if let footer { PhxText(footer, variant: .bodySm, color: .secondary).padding(.horizontal, 4) }
        }
    }
}

/// Thẻ một nhóm: tiêu đề nhóm, nội dung, chú thích.
struct SectionCard<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content
    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { PhxText(title, variant: .titleSm, color: .secondary).padding(.leading, 4) }
            PhxCard(variant: .outlined) { VStack(spacing: 0) { content } }
            if let footer { PhxText(footer, variant: .bodySm, color: .secondary).padding(.horizontal, 4) }
        }
    }
}

// MARK: - Smart Scan

private struct SmartScanRoot: View {
    @EnvironmentObject private var model: AppModel
    let openResults: (Scope?) -> Void
    var body: some View {
        if model.scanning { ScanProgressView() }
        else if let result = model.latest { ScanSummaryView(result: result, openResults: openResults) }
        else { ScanStartView() }
    }
}

private struct ScanStartView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(AppModel.deepScanKey) private var deepScan = false
    /// Cùng nguồn số liệu với thanh menu; chỉ làm mới khi màn này đang hiện.
    @StateObject private var monitor = SystemMonitor()
    var body: some View {
        Page("Smart Scan", actions: {
            PhxButton("Chọn thư mục", variant: .secondary, size: .small, leadingIcon: .folderAddOutline) { model.chooseFolder() }
                .help("Quét một thư mục dự án (⌘O)").disabled(model.busy)
        }, content: {
            ScrollView {
                VStack(spacing: 28) {
                    hero
                    // Ba widget hero Photonix dùng chung với thanh menu (SystemWidgets.swift).
                    HStack(alignment: .top, spacing: 16) {
                        DiskWidget(disk: monitor.snapshot.disk, health: monitor.health)
                        MemoryWidget(snapshot: monitor.snapshot, history: monitor.memoryHistory)
                        LastScanWidget(history: model.history, busy: model.busy) { model.show() }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    scopeWidget
                }
                .frame(maxWidth: 960)
                .padding(.horizontal, 32).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
        }, bottom: {
            StatusBar(text: "Quét chỉ đọc — không có gì bị xóa cho đến khi bạn xem lại và xác nhận")
        })
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    // CTA chính: một nút lớn duy nhất ở giữa, lựa chọn phụ là nút tertiary.
    private var hero: some View {
        VStack(spacing: 12) {
            PhxIllustrationView(.search, tone: .accent, size: 112)
            PhxText("Giải phóng dung lượng cho máy Mac", variant: .headlineLg, align: .center)
            PhxText("Tìm cache công cụ, gói phiên bản cũ và output build trong dự án. Bạn xem tác động của từng mục trước khi quyết định dọn.",
                    variant: .bodyLg, color: .secondary, align: .center)
                .frame(maxWidth: 560)
            PhxButton("Quét máy Mac", variant: .brand, size: .large, shape: .pill, leadingIcon: .searchOutline) { model.scan() }
                .shortcut(.return, modifiers: []) { model.scan() }
                .disabled(model.busy)
                .padding(.top, 12)
            PhxButton("hoặc quét một thư mục dự án…", variant: .tertiary, size: .small, leadingIcon: .folderSearchOutline) {
                model.chooseFolder()
            }
            .disabled(model.busy)
        }
    }

    private var scopeWidget: some View {
        PhxWidgetCard(title: "Phạm vi quét") {
            ForEach([Scope.global, .installed, .project], id: \.self) { scope in
                ScopeRow(icon: scope.icon, title: scope.title, detail: scope.summary) {
                    PhxText(scope == .global ? "~/Library" : scope == .installed ? "toolchains" : "~/",
                            variant: .codeSm, color: .secondary)
                }
                PhxDivider()
            }
            ScopeRow(icon: .sparklesOutline, title: "Quét chuyên sâu",
                     detail: "Thêm vị trí ngoài home: bản cập nhật dở dang trong $TMPDIR, bộ cài macOS.") {
                PhxSwitch(checked: deepScan, size: .small) { deepScan = $0 }
                    .disabled(model.busy)
                    .accessibilityLabel("Quét chuyên sâu")
            }
        }
    }
}

/// Một dòng trong thẻ Phạm vi quét: biểu tượng, tiêu đề, mô tả và phần phụ bên phải.
private struct ScopeRow<Trailing: View>: View {
    let icon: PhxIcon
    let title: String
    let detail: String
    @ViewBuilder var trailing: Trailing
    @Environment(\.colorTokens) private var colors
    var body: some View {
        HStack(spacing: 12) {
            PhxIconView(icon, size: 22, color: colors.foregroundBrandPrimary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                PhxText(title, variant: .titleSm)
                PhxText(detail, variant: .bodySm, color: .secondary)
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

private struct ScanProgressView: View {
    @EnvironmentObject private var model: AppModel
    @State private var stopping = false
    @Environment(\.colorTokens) private var colors
    private var progress: ScanProgress { model.progress }
    private var phases: [ScanPhase] {
        let scopes: [(Scope, ScanPhase)] = [(.global, .global), (.installed, .installed), (.project, .projects)]
        return scopes.filter { progress.includedScopes.contains($0.0) }.map(\.1) + [.sizing]
    }
    private var step: Int { phases.firstIndex(of: progress.phase).map { $0 + 1 } ?? 0 }

    var body: some View {
        Page("Smart Scan", content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PhxCard(variant: .outlined) {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 14) {
                                PhxIllustrationView(.hourglass, tone: .accent, size: 56)
                                VStack(alignment: .leading, spacing: 2) {
                                    PhxText(progress.phase == .sizing ? "Đang đo dung lượng…" : "Đang nhận diện dữ liệu…",
                                            variant: .headlineSm)
                                    PhxText(step == 0 ? "Đang chuẩn bị" : "Bước \(step)/\(phases.count)",
                                            variant: .bodyMd, color: .secondary).monospacedDigit()
                                }
                            }
                            PhxProgress(value: progress.fraction.map { $0 * 100 })
                            PhxText(progress.message, variant: .codeSm, color: .secondary, truncate: true)
                                .help(progress.message)
                        }
                        .padding(20)
                    }
                    SectionCard {
                        InfoRow(label: "Dung lượng đã đo", value: bytes(progress.measuredBytes))
                        InfoRow(label: "Mục đã nhận diện", value: "\(progress.found)")
                        InfoRow(label: "Thư mục đã duyệt", value: "\(progress.visited)", divider: false)
                    }
                    SectionCard("Giai đoạn") {
                        stage("Cache công cụ", phase: .global, scope: .global)
                        stage("Gói & phiên bản", phase: .installed, scope: .installed)
                        stage("Output dự án", phase: .projects, scope: .project)
                        stage("Đo dung lượng", phase: .sizing, scope: nil, divider: false)
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 32).padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
        }, bottom: {
            ActionBar(title: stopping ? "Đang dừng…" : "Đang quét · \(progress.found) mục · \(bytes(progress.measuredBytes))",
                      detail: stopping ? "Dừng sau tác vụ hiện tại; chưa có gì bị xóa."
                                       : "Quét chỉ đọc, dừng bất cứ lúc nào cũng an toàn (⌘.).") {
                PhxButton("Dừng quét", variant: .secondary, size: .small, leadingIcon: .stopFilled) { stopping = true; model.cancelScan() }
                    .help("Dừng sau tác vụ hiện tại (⌘.)")
                    .disabled(stopping)
            }
        })
    }

    private func stage(_ title: String, phase: ScanPhase, scope: Scope?, divider: Bool = true) -> some View {
        let included = scope.map { progress.includedScopes.contains($0) } ?? true
        let active = included && progress.phase == phase
        let done = included && progress.phase.rawValue > phase.rawValue
        let detail = !included ? "Không trong lần quét này"
            : scope.map { "\(progress.counts[$0, default: 0]) mục đã nhận diện" } ?? "Đo dung lượng trên ổ đĩa"
        return RowItem(title, detail: detail, divider: divider, leading: {
            PhxIconView(done ? .checkCircleOutline : active ? .refreshOutline : .clockInOutline, size: 20,
                        color: done ? colors.foregroundAccentGreen : active ? colors.foregroundBrandPrimary : colors.foregroundNeutralSecondary)
        }, trailing: {
            if active { PhxSpinner(size: .small) }
            else { StatusBadge(text: done ? "Xong" : included ? "Đang chờ" : "Bỏ qua", tone: done ? .success : .neutral) }
        })
        .opacity(included ? 1 : 0.55)
    }
}

private struct ScanSummaryView: View {
    let result: ScanResult
    let openResults: (Scope?) -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorTokens) private var colors

    var body: some View {
        Page("Smart Scan", onBack: { model.resetScan() }, actions: {
            PhxButton("Quét lại", variant: .secondary, size: .small, leadingIcon: .refreshOutline) { model.scan() }
                .help("Quét lại máy Mac (⌘R)").disabled(model.busy)
        }, content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SectionCard {
                        HStack(alignment: .center, spacing: 16) {
                            PhxIllustrationView(result.items.isEmpty ? .checkCircle : .archive, tone: .accent, size: 72)
                            Figure(value: bytes(result.total),
                                   caption: "Dữ liệu tìm thấy · \(result.date.formatted(date: .abbreviated, time: .shortened))",
                                   variant: .displaySm)
                            Spacer(minLength: 0)
                        }
                        .padding(16)
                        PhxDivider()
                        InfoRow(label: "Đã nhận diện", value: "\(result.items.count) mục")
                        InfoRow(label: "Có thể tạo lại", value: bytes(uniqueBytes(result.items.filter { $0.category == .safe })))
                        InfoRow(label: "Cần xem lại", value: "\(result.items.filter { $0.category == .review }.count) mục", divider: false)
                    }
                    SectionCard("Dữ liệu theo phạm vi",
                                footer: "Đánh dấu ô để chọn cả nhóm, hoặc mở nhóm để xem từng mục. Dung lượng thực giải phóng có thể thấp hơn số liệu tìm thấy.") {
                        ForEach([Scope.global, .installed, .project], id: \.self) { scope in group(scope) }
                        RowItem("Tất cả mục", divider: false, onTap: { openResults(nil) }, leading: {
                            PhxIconView(.listBulletOutline, size: 20, color: colors.foregroundNeutralSecondary).frame(width: 52, alignment: .trailing)
                        }, trailing: {
                            PhxText("\(result.items.count)", color: .secondary).monospacedDigit()
                            PhxIconView(.chevronRightSmallOutline, size: 18, color: colors.foregroundNeutralSecondary)
                        })
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 32).padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
        }, bottom: { CleanActionBar() })
    }

    private func group(_ scope: Scope) -> some View {
        let items = result.items.filter { $0.scope == scope }
        let ids = Set(items.filter(\.selectable).map(\.id))
        let count = ids.intersection(model.selected).count
        return RowItem(scope.title, detail: "\(items.count) mục · \(items.filter { $0.category == .review }.count) cần xem lại",
                       onTap: items.isEmpty ? nil : { openResults(scope) }, leading: {
            PhxCheckbox(checked: count > 0 && count == ids.count, indeterminate: count > 0 && count < ids.count, size: .small) { on in
                guard !model.busy else { return }
                if on { model.selected.formUnion(ids) } else { model.selected.subtract(ids) }
            }
            .disabled(ids.isEmpty || model.busy)
            PhxIconView(scope.icon, size: 20, color: colors.foregroundBrandPrimary)
        }, trailing: {
            PhxText(bytes(uniqueBytes(items)), color: .secondary).monospacedDigit()
            PhxIconView(.chevronRightSmallOutline, size: 18, color: colors.foregroundNeutralSecondary)
        })
        .opacity(items.isEmpty ? 0.5 : 1)
    }
}

/// Thanh dọn dẹp dùng chung cho màn tổng quan và danh sách kết quả.
private struct CleanActionBar: View {
    @EnvironmentObject private var model: AppModel
    var detail: String? = nil
    var body: some View {
        let marked = model.selectedItems
        ActionBar(title: marked.isEmpty ? "Chưa đánh dấu mục nào"
                                         : "\(marked.count) mục đã đánh dấu · \(bytes(uniqueBytes(marked)))",
                  detail: detail ?? (marked.isEmpty ? "Tích ô bên cạnh nhóm hoặc mục để chọn những gì cần dọn."
                                                    : "Bạn sẽ xem trước lệnh dọn và xác nhận trước khi chạy.")) {
            if marked.isEmpty {
                PhxButton("Đánh dấu mục có thể tạo lại", variant: .secondary, size: .small, leadingIcon: .checkDoubleOutline) {
                    model.markRegenerable()
                }
                .help("Chọn mọi cache và output build có thể tạo lại tự động")
                .disabled(model.regenerableIDs.isEmpty || model.busy)
            } else {
                PhxButton("Bỏ đánh dấu", variant: .tertiary, size: .small) { model.selected.removeAll() }.disabled(model.busy)
            }
            PhxButton("Dọn dẹp…", variant: .brand, size: .small, leadingIcon: .trashOutline) { model.prepare() }
                .shortcut(.delete) { model.prepare() }
                .help("Xem lệnh dọn các mục đã đánh dấu (⌘⌫)")
                .disabled(marked.isEmpty || model.busy)
        }
    }
}

// MARK: - Results

private struct ResultsView: View {
    @EnvironmentObject private var model: AppModel
    let back: () -> Void
    @State private var scope: Scope?
    @State private var filter: ResultFilter = .all
    @State private var query = ""
    @State private var minimum: Int64 = 0
    /// Dòng đang xem trong bảng chi tiết — khác với "đánh dấu để dọn" (model.selected).
    @State private var focused: String?
    @State private var showInspector: Bool
    @State private var sort: PhxDataTableSort? = PhxDataTableSort(key: "size", direction: .descending)

    init(initialScope: Scope?, initialFocus: String?, back: @escaping () -> Void) {
        self.back = back
        _scope = State(initialValue: initialScope)
        _focused = State(initialValue: initialFocus)
        _showInspector = State(initialValue: initialFocus != nil)
    }
    private var allItems: [ScanItem] { model.latest?.items ?? [] }
    private var filtered: [ScanItem] {
        let rows = allItems.filter { item in
            (scope == nil || item.scope == scope)
            && (filter != .safe || item.category == .safe) && (filter != .review || item.category == .review)
            && item.size >= minimum
            && (query.isEmpty || (item.title + item.path + item.tool).localizedCaseInsensitiveContains(query))
        }
        guard let sort else { return rows }
        let ascending = sort.direction == .ascending
        func order<T: Comparable>(_ a: T, _ b: T) -> Bool { ascending ? a < b : a > b }
        return rows.sorted { a, b in
            switch sort.key {
            case "title": return order(a.title.localizedLowercase, b.title.localizedLowercase)
            case "scope": return order(a.scope.title, b.scope.title)
            case "tool": return order(a.tool, b.tool)
            case "path": return order(a.path, b.path)
            default: return order(a.size, b.size)
            }
        }
    }
    private var focusedItem: ScanItem? { focused.flatMap { id in allItems.first { $0.id == id } } }

    /// Ô chọn của bảng chính là "đánh dấu để dọn"; mục không dọn tự động được thì bỏ qua.
    private var marked: Binding<Set<String>> {
        Binding(get: { model.selected }, set: { next in
            guard !model.busy else { return }
            let selectable = Set(allItems.filter(\.selectable).map(\.id))
            model.selected = next.intersection(selectable)
        })
    }

    var body: some View {
        Page(scope?.title ?? "Tất cả mục", onBack: back, actions: {
            PhxSearchField(text: $query, placeholder: "Tìm", size: .small).textFieldStyle(.plain).frame(width: 220)
            PhxIconButton(.refreshOutline, variant: .tertiary, size: .small, accessibilityLabel: "Quét lại") { model.scan() }
                .help("Quét lại máy Mac (⌘R)").disabled(model.busy)
            PhxIconButton(.layoutSidebarRightOutline, variant: showInspector ? .secondary : .tertiary, size: .small,
                          accessibilityLabel: showInspector ? "Ẩn chi tiết" : "Hiện chi tiết") { showInspector.toggle() }
                .help(showInspector ? "Ẩn chi tiết" : "Hiện chi tiết")
        }, content: {
            VStack(spacing: 0) {
                filterBar
                HStack(spacing: 0) {
                    Group {
                        if filter == .skipped { skippedList }
                        else { table }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showInspector {
                        PhxDivider(orientation: .vertical)
                        inspector.frame(width: 360)
                    }
                }
                // Ưu tiên hàng bảng: không có thì VStack chia đôi chiều cao với thanh lọc
                // và bảng bị đẩy xuống giữa trang.
                .frame(maxHeight: .infinity, alignment: .top)
                .layoutPriority(1)
            }
        }, bottom: {
            if filter == .skipped {
                StatusBar(text: "\(model.latest?.skipped.count ?? 0) vị trí đã bỏ qua")
            } else {
                CleanActionBar(detail: "Đang hiện \(filtered.count) mục · \(bytes(uniqueBytes(filtered)))")
            }
        })
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            PhxSegmentedControl(options: ResultFilter.allCases.map { PhxSegmentedItem(value: $0.rawValue, label: $0.title) },
                                value: filter.rawValue, size: .small) { filter = ResultFilter(rawValue: $0) ?? .all }
                .fixedSize()
            Spacer(minLength: 12)
            PhxDropdown(options: [PhxDropdownOption(id: "all", label: "Mọi phạm vi")]
                        + [Scope.global, .installed, .project].map { PhxDropdownOption(id: $0.rawValue, label: $0.title) },
                        selection: Binding(get: { scope?.rawValue ?? "all" },
                                           set: { scope = $0.flatMap(Scope.init(rawValue:)) }),
                        leadingIcon: .folderSearchOutline, size: .small)
                .frame(width: 190)
            PhxDropdown(options: [PhxDropdownOption(id: "0", label: "Mọi dung lượng"),
                                  PhxDropdownOption(id: "\(50 * mebibyte)", label: "≥ 50 MB"),
                                  PhxDropdownOption(id: "\(200 * mebibyte)", label: "≥ 200 MB"),
                                  PhxDropdownOption(id: "\(1024 * mebibyte)", label: "≥ 1 GB")],
                        selection: Binding(get: { "\(minimum)" }, set: { minimum = $0.flatMap { Int64($0) } ?? 0 }),
                        leadingIcon: .filterOutline, size: .small)
                .frame(width: 180)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24).padding(.bottom, 12)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private var columns: [PhxDataTableColumn<ScanItem>] {
        [
            PhxDataTableColumn("title", title: "Tên", minWidth: 200, sortable: true) { item in
                HStack(spacing: 6) {
                    PhxText(item.title, truncate: true)
                    if item.category == .review { StatusBadge(text: "Cần xem lại", tone: .warning) }
                    if item.isNew { StatusBadge(text: "Mới", tone: .info) }
                }
            },
            PhxDataTableColumn("scope", title: "Phạm vi", width: 130, sortable: true) { item in
                PhxText(item.scope.title, color: .secondary, truncate: true)
            },
            PhxDataTableColumn("tool", title: "Công cụ", width: 90, sortable: true) { item in
                PhxText(item.tool, color: .secondary, truncate: true)
            },
            PhxDataTableColumn("path", title: "Đường dẫn", minWidth: 200, sortable: true) { item in
                PhxText(displayPath(item.path), color: .secondary, truncate: true).help(item.path)
            },
            PhxDataTableColumn("size", title: "Dung lượng", width: 110, alignment: .trailing, sortable: true) { item in
                PhxText(item.sizeText).monospacedDigit()
            }
        ]
    }

    private var table: some View {
        GeometryReader { geo in PhxDataTable(columns: columns, rows: filtered, id: \.id, size: .small,
                     selection: marked, sort: $sort, maxHeight: max(geo.size.height - 12, 120),
                     onRowTap: { item in focused = item.id; showInspector = true },
                     rowActions: { item in
                         AnyView(HStack(spacing: 4) {
                             PhxIconButton(.folderOpenOutline, variant: .tertiary, size: .xsmall,
                                           accessibilityLabel: "Hiện trong Finder") { model.reveal(item.path) }
                             PhxIconButton(.copyOutline, variant: .tertiary, size: .xsmall,
                                           accessibilityLabel: "Sao chép đường dẫn") { copy(item.path) }
                         })
                     },
                     emptyContent: AnyView(
                        query.isEmpty
                        ? PhxEmpty(.documentSearch, title: "Không có mục phù hợp", description: "Thử đổi phạm vi hoặc bộ lọc dung lượng.")
                        : PhxEmpty(.search, title: "Không có kết quả cho “\(query)”", description: "Kiểm tra chính tả hoặc thử từ khóa khác."))) }
            .padding(.horizontal, 24).padding(.bottom, 12)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var inspector: some View {
        if let item = focusedItem { ItemInspector(item: item) }
        else {
            PhxEmpty(.clipboard, title: "Chưa chọn mục nào", description: "Bấm một dòng để xem tác động và lệnh dọn.")
                .frame(maxHeight: .infinity)
        }
    }

    private var skippedList: some View {
        Group {
            if (model.latest?.skipped ?? []).isEmpty {
                PhxEmpty(.checkCircle, tone: .accent, title: "Không có mục bị bỏ qua")
            } else {
                ScrollView {
                    SectionCard {
                        let skipped = model.latest?.skipped ?? []
                        ForEach(Array(skipped.enumerated()), id: \.element.id) { index, item in
                            SkippedRow(item: item, divider: index < skipped.count - 1)
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 16)
                }
            }
        }
    }
}

private struct SkippedRow: View {
    let item: SkippedPath
    let divider: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorTokens) private var colors
    var body: some View {
        RowItem(displayPath(item.path), detail: item.reason, divider: divider, leading: {
            PhxIconView(.alertCircleOutline, size: 20, color: colors.foregroundAccentOrange)
        }, trailing: {
            PhxIconButton(.folderOpenOutline, variant: .tertiary, size: .xsmall, accessibilityLabel: "Hiện trong Finder") { model.reveal(item.path) }
            PhxIconButton(.copyOutline, variant: .tertiary, size: .xsmall, accessibilityLabel: "Sao chép đường dẫn") { copy(item.path) }
        })
    }
}

private struct ItemInspector: View {
    let item: ScanItem
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let isSelected = model.selected.contains(item.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    PhxText(item.title, variant: .titleMd)
                    PhxText(item.sizeText, variant: .headlineMd).monospacedDigit()
                    HStack(spacing: 6) {
                        StatusBadge(text: item.category == .safe ? "Có thể tạo lại" : "Cần xem lại",
                                    tone: item.category == .safe ? .success : .warning)
                        if item.delta >= mebibyte { StatusBadge(text: "Tăng +" + bytes(item.delta), tone: .warning) }
                        else if item.isNew { StatusBadge(text: "Mới", tone: .info) }
                    }
                }
                if item.selectable {
                    SectionCard {
                        RowItem("Đánh dấu để dọn", divider: false, trailing: {
                            PhxSwitch(checked: isSelected, size: .small) { model.toggle(item, checked: $0) }
                                .disabled(model.busy)
                        })
                    }
                } else {
                    PhxAlert(item.clean.kind == .guide ? "Cần dọn bằng công cụ đã tạo ra mục này; xem hướng dẫn bên dưới."
                                                       : "Chưa có cách dọn an toàn cho mục này.", variant: .info)
                }
                if item.partialSize == true {
                    PhxAlert("Có thư mục con không đọc được, dung lượng thực có thể lớn hơn.", variant: .warning)
                }
                SectionCard("Tác động khi dọn") {
                    PhxText(item.impact, color: .secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                SectionCard("Thông tin") {
                    InfoRow(label: "Công cụ", value: item.tool)
                    InfoRow(label: "Phạm vi", value: item.scope.title)
                    InfoRow(label: "Cách dọn", value: item.clean.kind.title)
                    InfoRow(label: "Lần quét trước", value: item.previousSize.map(bytes) ?? "—")
                    InfoRow(label: "Sửa gần nhất", value: item.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Không xác định",
                            divider: false)
                }
                PhxCodeBlock("Đường dẫn", code: item.path, language: "bash",
                             actions: [PhxCodeBlockAction(.folderOpenOutline, accessibilityLabel: "Hiện trong Finder") { model.reveal(item.path) }])
                PhxCodeBlock(item.clean.kind == .official ? "Lệnh của công cụ" : item.selectable ? "Thao tác" : "Hướng dẫn",
                             code: (item.clean.cwd.map { "cd " + shellQuote($0) + " && " } ?? "") + item.clean.command,
                             language: "bash")
            }
            .padding(20)
        }
    }
}

// MARK: - History

private struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    let openSmartScan: () -> Void
    @State private var sort: PhxDataTableSort? = PhxDataTableSort(key: "date", direction: .descending)

    private var rows: [ScanResult] {
        let ascending = sort?.direction == .ascending
        func order<T: Comparable>(_ a: T, _ b: T) -> Bool { ascending ? a < b : a > b }
        return model.history.sorted { a, b in
            switch sort?.key {
            case "count": return order(a.items.count, b.items.count)
            case "visited": return order(a.visited, b.visited)
            case "total": return order(a.total, b.total)
            default: return order(a.date, b.date)
            }
        }
    }

    var body: some View {
        Page("Lịch sử quét", actions: {
            PhxButton("Hiện trong Finder", variant: .secondary, size: .small, leadingIcon: .folderOpenOutline) {
                model.reveal(model.storage.directory.appendingPathComponent("history.json").path)
            }
            .help("Hiện file lịch sử trong Finder")
        }, content: {
            if model.history.isEmpty {
                PhxEmpty(.schedule, title: "Chưa có lượt quét",
                         description: "Kết quả sẽ được lưu trên máy sau lần quét đầu tiên.") {
                    PhxButton("Mở Smart Scan", variant: .secondary, size: .small, action: openSmartScan)
                }
                .frame(maxHeight: .infinity)
            } else {
                GeometryReader { geo in PhxDataTable(columns: [
                    PhxDataTableColumn<ScanResult>("date", title: "Thời gian", minWidth: 200, sortable: true) { scan in
                        PhxText(scan.date.formatted(date: .abbreviated, time: .shortened))
                    },
                    PhxDataTableColumn("count", title: "Số mục", width: 100, alignment: .trailing, sortable: true) { scan in
                        PhxText("\(scan.items.count)").monospacedDigit()
                    },
                    PhxDataTableColumn("visited", title: "Thư mục đã duyệt", width: 160, alignment: .trailing, sortable: true) { scan in
                        PhxText("\(scan.visited)", color: .secondary).monospacedDigit()
                    },
                    PhxDataTableColumn("total", title: "Dung lượng", width: 130, alignment: .trailing, sortable: true) { scan in
                        PhxText(bytes(scan.total)).monospacedDigit()
                    }
                ], rows: rows, id: \.id, size: .small, sort: $sort, maxHeight: max(geo.size.height - 12, 120),
                   onRowTap: { scan in model.show(scan); openSmartScan() }) }
                .padding(.horizontal, 24).padding(.bottom, 12)
                .frame(maxHeight: .infinity, alignment: .top)
                .help("Bấm một lượt quét để mở lại kết quả")
            }
        }, bottom: {
            StatusBar(text: "\(model.history.count) lượt quét · lưu tối đa \(UserDefaults.standard.object(forKey: AppModel.historyLimitKey) as? Int ?? HistoryStore.defaultLimit) lượt trên máy này")
        })
    }
}

// MARK: - Script sheet

struct ScriptPreview: View {
    let plan: CleanupPlan
    @EnvironmentObject private var model: AppModel
    @State private var confirming = false
    private var showsLog: Bool { model.running || model.finished }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    PhxText(model.running ? "Đang dọn dẹp" : model.finished ? "Kết quả dọn dẹp" : "Xem trước script dọn dẹp",
                            variant: .headlineSm)
                    PhxText("\(plan.items.count) mục · \(bytes(plan.total)) · \(plan.steps) bước", color: .secondary)
                        .monospacedDigit()
                }
                Spacer()
                if model.running { PhxSpinner(size: .small) }
            }
            if model.finished {
                PhxAlert(model.exitCode == 0 ? "Hoàn tất. Đang cập nhật kết quả quét." : "Có bước lỗi. Kiểm tra log trước khi thử lại.",
                         variant: model.exitCode == 0 ? .success : .warning)
            }
            if let error = model.error {
                PhxAlert(error, variant: .error)
            }
            PhxCodeBlock(showsLog ? "cleanup.log" : "cleanup.sh",
                         code: showsLog ? (model.output.isEmpty ? "Đang chờ output…" : model.output) : plan.content,
                         language: "bash", maxHeight: 400)
                .frame(maxHeight: .infinity, alignment: .top)
            PhxText("Lệnh clean có thể dọn thêm output liên quan của công cụ. Hãy đóng dự án và công cụ liên quan trước khi chạy.",
                    variant: .bodySm, color: .secondary)
            HStack(spacing: 8) {
                if let url = model.scriptURL {
                    PhxButton("Hiện script trong Finder", variant: .tertiary, size: .small, leadingIcon: .folderOpenOutline) {
                        model.reveal(url.path)
                    }
                }
                Spacer()
                PhxButton(model.finished ? "Xong" : "Đóng", variant: .secondary, size: .small) { model.plan = nil }
                    .shortcut(.escape, modifiers: []) { model.plan = nil }
                    .disabled(model.running)
                if !model.finished {
                    PhxButton("Chạy dọn dẹp…", variant: .brand, size: .small, leadingIcon: .trashOutline) { confirming = true }
                        .shortcut(.return, modifiers: []) { confirming = true }
                        .disabled(model.busy)
                }
            }
        }
        .padding(24)
        .frame(width: 820, height: 640)
        .modifier(PageBackground())
        .phxConfirmWarningDialog(isPresented: $confirming, title: "Chạy \(plan.steps) bước dọn dẹp?",
                                 description: "Dữ liệu đã xóa không thể hoàn tác. Đóng công cụ và dự án liên quan trước khi chạy.",
                                 actions: [PhxDialogAction("Hủy", variant: .secondary, action: {}),
                                           PhxDialogAction("Dọn dẹp", variant: .primary, action: onMain { [model] in model.execute() })])
        .deepCleanTheme()
    }
}

// MARK: - Shared bits

func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

// MARK: - Settings

/// Trang Cài đặt trong ngăn điều hướng: các thẻ nhóm, mỗi dòng một tùy chọn.
/// ⌘, và nút bánh răng trên thanh menu đều mở trang này.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorTokens) private var colors
    @AppStorage("appearanceMode") private var appearance: AppAppearance = .system
    @AppStorage(AppModel.reopenLastKey) private var reopenLast = false
    @AppStorage(binarySizesKey) private var binarySizes = false
    @AppStorage(AppModel.bounceKey) private var bounce = true
    @AppStorage(AppModel.deepScanKey) private var deepScan = false
    @AppStorage(AppModel.historyLimitKey) private var historyLimit = HistoryStore.defaultLimit
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    @State private var confirmClear = false

    var body: some View {
        Page("Cài đặt", content: {
            ScrollView {
                VStack(alignment: .leading, spacing: SpaceTokens.md) {
                    SettingsGroup("Chung") {
                        PhxListItem("Mở cùng macOS", description: "Tự động chạy Deep Clean trên thanh menu khi đăng nhập.",
                                    leading: .icon(.powerOutline),
                                    trailing: .toggle(isOn: launchAtLogin, onChange: onMain { (on: Bool) in
                                        launchAtLogin = on
                                        setLaunchAtLogin(on)
                                    }), divider: true)
                        PhxListItem("Giao diện", description: appearance.description, leading: .icon(.paletteOutline),
                                    trailingContent: AnyView(dropdown(AppAppearance.allCases.map { PhxDropdownOption(id: $0.rawValue, label: $0.title) },
                                                                      appearance.rawValue) { appearance = AppAppearance(rawValue: $0) ?? .system }),
                                    divider: true)
                        PhxListItem("Khi mở Deep Clean", leading: .icon(.appWindowOutline),
                                    trailingContent: AnyView(dropdown([PhxDropdownOption(id: "start", label: "Màn hình bắt đầu"),
                                                                       PhxDropdownOption(id: "last", label: "Kết quả quét gần nhất")],
                                                                      reopenLast ? "last" : "start") { reopenLast = $0 == "last" }),
                                    divider: true)
                        PhxListItem("Đơn vị dung lượng", description: "Finder và Cài đặt hệ thống dùng thập phân (1 GB = 1000 MB).",
                                    leading: .icon(.rulerOutline),
                                    trailingContent: AnyView(dropdown([PhxDropdownOption(id: "decimal", label: "Thập phân — như Finder"),
                                                                       PhxDropdownOption(id: "binary", label: "Nhị phân — 1 GB = 1024 MB")],
                                                                      binarySizes ? "binary" : "decimal") { binarySizes = $0 == "binary" }))
                    }

                    SettingsGroup("Thanh menu & thông báo",
                                  footer: "Đóng cửa sổ chính sẽ ẩn ứng dụng khỏi Dock và tiếp tục giữ biểu tượng trên thanh menu.") {
                        PhxListItem("Thanh menu", leading: .icon(.menuOutline), trailing: .text("Luôn hiển thị"), divider: true)
                        PhxListItem("Nảy biểu tượng trên Dock khi quét xong", description: "Chỉ khi bạn đang dùng ứng dụng khác.",
                                    leading: .icon(.bellOutline),
                                    trailing: .toggle(isOn: bounce, onChange: onMain { (on: Bool) in bounce = on }))
                    }

                    SettingsGroup("Quét") {
                        PhxListItem("Quét chuyên sâu",
                                    description: "Thêm vị trí ngoài home: bản cập nhật dở dang trong $TMPDIR và bộ cài macOS.",
                                    leading: .icon(.folderSearchOutline),
                                    trailing: .toggle(isOn: deepScan, onChange: onMain { (on: Bool) in deepScan = on }),
                                    multiline: true)
                    }

                    SettingsGroup("Lịch sử & dữ liệu",
                                  footer: "Lịch sử quét, script dọn dẹp và nhật ký gỡ cài đặt chỉ lưu trên máy này, trong Application Support › Deep Clean.") {
                        PhxListItem("Giữ lại", leading: .icon(.historyOutline),
                                    trailingContent: AnyView(dropdown([10, 30, 100].map { PhxDropdownOption(id: "\($0)", label: "\($0) lượt quét gần nhất") },
                                                                      "\(historyLimit)") { historyLimit = Int($0) ?? HistoryStore.defaultLimit }),
                                    divider: true)
                        PhxListItem("Đã lưu", description: "\(model.history.count) lượt", leading: .icon(.databaseOutline),
                                    trailingContent: AnyView(
                                        PhxButton("Xóa lịch sử…", variant: .secondary, size: .small, leadingIcon: .trashOutline) { confirmClear = true }
                                            .disabled(model.history.isEmpty || model.busy)),
                                    divider: true)
                        PhxListItem("Dữ liệu ứng dụng", leading: .icon(.folderOutline),
                                    trailingContent: AnyView(
                                        PhxButton("Hiện trong Finder", variant: .tertiary, size: .small, leadingIcon: .folderOpenOutline) {
                                            model.reveal(model.storage.directory.path)
                                        }))
                    }

                    SettingsGroup("Về Deep Clean",
                                  footer: "Kèm theo dòng phiên bản này khi báo lỗi để biết đang chạy bản build nào.") {
                        PhxListItem("Phiên bản", leading: .icon(.tagOutline), trailing: .text(Self.appVersion), divider: true)
                        PhxListItem("macOS", leading: .icon(.appleOutline), trailing: .text(Self.systemVersion), divider: true)
                        PhxListItem("Thông tin phiên bản", description: "Sao chép phiên bản app và macOS vào clipboard.",
                                    leading: .icon(.copyOutline),
                                    trailingContent: AnyView(
                                        PhxButton("Sao chép", variant: .tertiary, size: .small, leadingIcon: .copyOutline) {
                                            copy("Deep Clean \(Self.appVersion) · macOS \(Self.systemVersion)")
                                        }))
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(SpaceTokens.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        })
        .onAppear { launchAtLogin = (SMAppService.mainApp.status == .enabled) }
        .phxConfirmErrorDialog(isPresented: Binding(get: { loginItemError != nil }, set: { if !$0 { loginItemError = nil } }),
                               title: "Không thể cập nhật mục đăng nhập", description: loginItemError,
                               actions: [PhxDialogAction("Đóng", variant: .secondary, action: {}),
                                         PhxDialogAction("Mở Cài đặt hệ thống", variant: .primary,
                                                         action: onMain { SMAppService.openSystemSettingsLoginItems() })])
        .phxConfirmWarningDialog(isPresented: $confirmClear, title: "Xóa toàn bộ lịch sử quét?",
                                 description: "\(model.history.count) lượt quét sẽ bị xóa khỏi máy này và không thể khôi phục. Dữ liệu trên ổ đĩa không bị ảnh hưởng.",
                                 actions: [PhxDialogAction("Hủy", variant: .secondary, action: {}),
                                           PhxDialogAction("Xóa lịch sử", variant: .primary, action: onMain { [model] in model.clearHistory() })])
    }

    /// Icon dẫn đầu của một dòng cài đặt: cùng cỡ và màu với các danh sách khác trong app.
    private func rowIcon(_ icon: PhxIcon) -> some View {
        PhxIconView(icon, size: 20, color: colors.foregroundNeutralSecondary)
    }

    /// Phiên bản app: "1.1.0 (12)" — short version kèm build để phân biệt các bản build cùng số.
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        if let build, build != short, !build.isEmpty { return "\(short) (\(build))" }
        return short
    }

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
    }

    private func dropdown(_ options: [PhxDropdownOption], _ value: String, onChange: @escaping (String) -> Void) -> some View {
        PhxDropdown(options: options, selection: Binding(get: { value }, set: { if let next = $0 { onChange(next) } }), size: .medium) // 36pt, cao bằng PhxButton .small trong cùng danh sách
            .frame(width: 250)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let current = (SMAppService.mainApp.status == .enabled)
        guard enabled != current else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            loginItemError = error.localizedDescription
        }
    }
}
