import SwiftUI
import AppKit
import DeepCleanCore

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
    var symbol: String {
        switch self {
        case .smartScan: return "sparkle.magnifyingglass"
        case .applications: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

/// Trang con của Smart Scan; nút quay lại là của NavigationStack.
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
    var symbol: String {
        switch self {
        case .global: return "internaldrive"
        case .installed: return "shippingbox"
        case .project: return "folder"
        }
    }
    var summary: String {
        switch self {
        case .global: return "Xcode · npm · pip · trình biên dịch"
        case .installed: return "Homebrew · Node.js · Python"
        case .project: return "node_modules · .next · build · target"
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

// MARK: - Root

struct SidebarSelectionKey: FocusedValueKey { typealias Value = Binding<SidebarItem?> }
extension FocusedValues {
    var sidebarSelection: Binding<SidebarItem?>? {
        get { self[SidebarSelectionKey.self] }
        set { self[SidebarSelectionKey.self] = newValue }
    }
}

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
        NavigationSplitView {
            List(selection: $sidebar) {
                Section("Dọn dẹp") {
                    Label(SidebarItem.smartScan.title, systemImage: SidebarItem.smartScan.symbol)
                        .badge(model.selected.count)
                        .tag(SidebarItem.smartScan)
                    Label(SidebarItem.applications.title, systemImage: SidebarItem.applications.symbol)
                        .badge(applications.chosen.count)
                        .tag(SidebarItem.applications)
                }
                Section("Hoạt động") {
                    Label(SidebarItem.history.title, systemImage: SidebarItem.history.symbol)
                        .tag(SidebarItem.history)
                }
                Section("Deep Clean") {
                    Label(SidebarItem.settings.title, systemImage: SidebarItem.settings.symbol)
                        .tag(SidebarItem.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                Label("Xử lý cục bộ trên máy", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 10)
            }
        } detail: {
            switch sidebar ?? .smartScan {
            case .smartScan:
                NavigationStack(path: $scanPath) {
                    SmartScanRoot(openResults: { scanPath = [.results($0)] })
                        .navigationDestination(for: ScanRoute.self) { route in
                            switch route {
                            case .results(let scope):
                                ResultsView(initialScope: scope, initialFocus: previewFocused)
                            }
                        }
                }
            case .applications:
                ApplicationsView(catalog: applications)
            case .history:
                HistoryView(openSmartScan: { sidebar = .smartScan; scanPath = [] })
            case .settings:
                SettingsView()
            }
        }
        // ⌘, và nút bánh răng trên thanh menu yêu cầu mở một trang qua model (kể cả khi cửa sổ vừa mở lại).
        .onChange(of: model.requestedSidebar, initial: true) { _, item in
            guard let item else { return }
            sidebar = item; model.requestedSidebar = nil
        }
        .focusedSceneValue(\.sidebarSelection, $sidebar)
        .alert("Đã xảy ra lỗi", isPresented: Binding(get: { model.error != nil && model.plan == nil },
                                                    set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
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
}

/// Thanh trạng thái dưới cửa sổ kiểu Finder: một dòng chữ nhỏ, không chứa nút.
struct StatusBar: View {
    let text: String
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity).frame(height: 24)
                .padding(.horizontal, 12)
        }
        .background(.bar)
    }
}

// MARK: - Smart Scan

private struct SmartScanRoot: View {
    @EnvironmentObject private var model: AppModel
    let openResults: (Scope?) -> Void
    var body: some View {
        Group {
            if model.scanning { ScanProgressView() }
            else if let result = model.latest { ScanSummaryView(result: result, openResults: openResults) }
            else { ScanStartView() }
        }
        .navigationTitle("Smart Scan")
    }
}

private struct ScanStartView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(AppModel.deepScanKey) private var deepScan = false
    @State private var disk = DiskSpace.startup()
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                hero
                HStack(alignment: .top, spacing: 16) {
                    diskWidget
                    lastScanWidget
                }
                .fixedSize(horizontal: false, vertical: true)
                scopeWidget
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 32).padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { disk = DiskSpace.startup() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar(text: "Quét chỉ đọc — không có gì bị xóa cho đến khi bạn xem lại và xác nhận")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.chooseFolder() } label: { Label("Chọn thư mục", systemImage: "folder.badge.plus") }
                    .help("Quét một thư mục dự án (⌘O)").disabled(model.busy)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.scan() } label: { Label("Quét", systemImage: "play.fill") }
                    .help("Quét máy Mac (⌘R)").disabled(model.busy)
            }
        }
    }

    // CTA chính: một nút lớn duy nhất ở giữa, lựa chọn phụ là link.
    private var hero: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 60, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .padding(.bottom, 4)
            Text("Giải phóng dung lượng cho máy Mac").font(.largeTitle.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Tìm cache công cụ, gói phiên bản cũ và output build trong dự án. Bạn xem tác động của từng mục trước khi quyết định dọn.")
                .font(.title3).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 560)
            Button { model.scan() } label: {
                Label("Quét máy Mac", systemImage: "magnifyingglass").frame(minWidth: 200)
            }
            .buttonStyle(.borderedProminent).controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction).disabled(model.busy)
            .padding(.top, 10)
            Button("hoặc quét một thư mục dự án…") { model.chooseFolder() }
                .buttonStyle(.link).disabled(model.busy)
        }
    }

    private var diskWidget: some View {
        WidgetCard(title: "Ổ đĩa khởi động", symbol: "internaldrive") {
            if let disk {
                VStack(alignment: .leading, spacing: 2) {
                    Text(bytes(disk.available)).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                    Text("còn trống trên \(bytes(disk.total)) · \(disk.name)").foregroundStyle(.secondary)
                }
                Gauge(value: disk.usedFraction) { EmptyView() }
                    .gaugeStyle(.linearCapacity)
                    .tint(disk.usedFraction > 0.9 ? Color.red : disk.usedFraction > 0.8 ? Color.orange : Color.accentColor)
                Text("Đã dùng \(disk.usedFraction.formatted(.percent.precision(.fractionLength(0))))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text("Không đọc được thông tin ổ đĩa.").foregroundStyle(.secondary)
            }
        }
    }

    private var lastScanWidget: some View {
        WidgetCard(title: "Lần quét gần nhất", symbol: "clock.arrow.circlepath") {
            if let last = model.history.last {
                VStack(alignment: .leading, spacing: 2) {
                    Text(bytes(last.total)).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                    Text("\(last.items.count) mục · \(last.date.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
                Button("Xem kết quả") { model.show() }.disabled(model.busy)
            } else {
                Text("Chưa quét lần nào").font(.title3.weight(.medium))
                Text("Kết quả mỗi lần quét được lưu trên máy để bạn so sánh trong Lịch sử quét.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var scopeWidget: some View {
        WidgetCard(title: "Phạm vi quét", symbol: "scope") {
            ForEach([Scope.global, .installed, .project], id: \.self) { scope in
                HStack(spacing: 12) {
                    Image(systemName: scope.symbol).font(.title3).foregroundStyle(.tint).frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(scope.title)
                        Text(scope.summary).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(scope == .global ? "~/Library" : scope == .installed ? "toolchains" : "~/")
                        .font(.callout.monospaced()).foregroundStyle(.secondary)
                }
                Divider()
            }
            HStack(spacing: 12) {
                Image(systemName: "scope").font(.title3).foregroundStyle(.tint).frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Quét chuyên sâu")
                    Text("Thêm vị trí ngoài home: bản cập nhật dở dang trong $TMPDIR, bộ cài macOS.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Quét chuyên sâu", isOn: $deepScan).labelsHidden()
                    .toggleStyle(.switch).disabled(model.busy)
            }
        }
    }
}

/// Ô thông tin trên màn hình Smart Scan: GroupBox chuẩn của macOS kèm tiêu đề có biểu tượng.
private struct WidgetCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
        } label: {
            Label(title, systemImage: symbol).font(.headline).padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity)
    }
}


private struct ScanProgressView: View {
    @EnvironmentObject private var model: AppModel
    @State private var stopping = false
    private var progress: ScanProgress { model.progress }
    private var phases: [ScanPhase] {
        let scopes: [(Scope, ScanPhase)] = [(.global, .global), (.installed, .installed), (.project, .projects)]
        return scopes.filter { progress.includedScopes.contains($0.0) }.map(\.1) + [.sizing]
    }
    private var step: Int { phases.firstIndex(of: progress.phase).map { $0 + 1 } ?? 0 }
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(progress.phase == .sizing ? "Đang đo dung lượng…" : "Đang nhận diện dữ liệu…")
                        .font(.title2.weight(.semibold))
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    HStack {
                        Text(progress.message).font(.callout.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(progress.message)
                        Spacer(minLength: 12)
                        Text(step == 0 ? "Đang chuẩn bị" : "Bước \(step)/\(phases.count)")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .padding(.vertical, 6)
            }
            Section {
                LabeledContent("Dung lượng đã đo", value: bytes(progress.measuredBytes))
                LabeledContent("Mục đã nhận diện", value: "\(progress.found)")
                LabeledContent("Thư mục đã duyệt", value: "\(progress.visited)")
            }
            .monospacedDigit()
            Section("Giai đoạn") {
                stage("Cache công cụ", phase: .global, scope: .global)
                stage("Gói & phiên bản", phase: .installed, scope: .installed)
                stage("Output dự án", phase: .projects, scope: .project)
                stage("Đo dung lượng", phase: .sizing, scope: nil)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ActionBar(title: stopping ? "Đang dừng…" : "Đang quét · \(progress.found) mục · \(bytes(progress.measuredBytes))",
                      detail: stopping ? "Dừng sau tác vụ hiện tại; chưa có gì bị xóa."
                                       : "Quét chỉ đọc, dừng bất cứ lúc nào cũng an toàn (⌘.).") {
                Button { stopping = true; model.cancelScan() } label: { Label("Dừng quét", systemImage: "stop.fill") }
                    .help("Dừng sau tác vụ hiện tại (⌘.)")
                    .disabled(stopping)
            }
        }
    }
    private func stage(_ title: String, phase: ScanPhase, scope: Scope?) -> some View {
        let included = scope.map { progress.includedScopes.contains($0) } ?? true
        let active = included && progress.phase == phase
        let done = included && progress.phase.rawValue > phase.rawValue
        let detail = !included ? "Không trong lần quét này"
            : scope.map { "\(progress.counts[$0, default: 0]) mục đã nhận diện" } ?? "Đo dung lượng trên ổ đĩa"
        return LabeledContent {
            if active { ProgressView().controlSize(.small) }
            else { Text(done ? "Xong" : included ? "Đang chờ" : "Bỏ qua").foregroundStyle(.secondary) }
        } label: {
            Label {
                Text(title)
                Text(detail)
            } icon: {
                Image(systemName: done ? "checkmark.circle.fill" : active ? "circle.dotted" : "circle")
                    .foregroundStyle(done ? Color.green : active ? Color.accentColor : Color.secondary)
            }
        }
        .opacity(included ? 1 : 0.55)
    }
}

private struct ScanSummaryView: View {
    let result: ScanResult
    let openResults: (Scope?) -> Void
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Form {
            Section {
                HStack(alignment: .center, spacing: 16) {
                    Image(systemName: result.items.isEmpty ? "checkmark.seal" : "externaldrive.badge.checkmark")
                        .font(.system(size: 40)).symbolRenderingMode(.hierarchical).foregroundStyle(.tint)
                        .frame(width: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bytes(result.total)).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                        Text("Dữ liệu tìm thấy · \(result.date.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
                LabeledContent("Đã nhận diện", value: "\(result.items.count) mục")
                LabeledContent("Có thể tạo lại", value: bytes(uniqueBytes(result.items.filter { $0.category == .safe })))
                LabeledContent("Cần xem lại", value: "\(result.items.filter { $0.category == .review }.count) mục")
            }
            .monospacedDigit()
            Section {
                ForEach([Scope.global, .installed, .project], id: \.self) { scope in group(scope) }
                Button { openResults(nil) } label: {
                    HStack {
                        Label("Tất cả mục", systemImage: "list.bullet")
                        Spacer()
                        Text("\(result.items.count)").monospacedDigit().foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } header: {
                Text("Dữ liệu theo phạm vi")
            } footer: {
                Text("Đánh dấu ô để chọn cả nhóm, hoặc mở nhóm để xem từng mục. Dung lượng thực giải phóng có thể thấp hơn số liệu tìm thấy.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) { CleanActionBar() }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.resetScan() } label: { Label("Quay lại", systemImage: "chevron.backward") }
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Về màn hình bắt đầu (⌘[) — kết quả vẫn lưu trong Lịch sử quét").disabled(model.busy)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.scan() } label: { Label("Quét lại", systemImage: "arrow.clockwise") }
                    .help("Quét lại máy Mac (⌘R)").disabled(model.busy)
            }
        }
    }
    private func group(_ scope: Scope) -> some View {
        let items = result.items.filter { $0.scope == scope }
        let ids = Set(items.filter(\.selectable).map(\.id))
        let count = ids.intersection(model.selected).count
        let state: Bool? = ids.isEmpty || count == 0 ? false : count == ids.count ? true : nil
        return HStack(spacing: 10) {
            TriStateCheckbox(state: state) { on in
                guard !model.busy else { return }
                if on { model.selected.formUnion(ids) } else { model.selected.subtract(ids) }
            }
            .disabled(ids.isEmpty || model.busy)
            .fixedSize()
            Button { openResults(scope) } label: {
                HStack {
                    Label {
                        Text(scope.title)
                        Text("\(items.count) mục · \(items.filter { $0.category == .review }.count) cần xem lại")
                    } icon: { Image(systemName: scope.symbol) }
                    Spacer()
                    Text(bytes(uniqueBytes(items))).monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(items.isEmpty)
        }
    }
}

/// Thanh hành động dưới cửa sổ (kiểu Software Update / nhập ảnh trong Photos):
/// tóm tắt bên trái, nút hành động chính bên phải — luôn ở cùng một chỗ, dễ thấy.
struct ActionBar<Actions: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline).monospacedDigit()
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 12)
                actions.controlSize(.large)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(.bar)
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
                Button("Đánh dấu mục có thể tạo lại") { model.markRegenerable() }
                    .help("Chọn mọi cache và output build có thể tạo lại tự động")
                    .disabled(model.regenerableIDs.isEmpty || model.busy)
            } else {
                Button("Bỏ đánh dấu") { model.selected.removeAll() }.disabled(model.busy)
            }
            Button { model.prepare() } label: { Label("Dọn dẹp…", systemImage: "trash") }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.delete, modifiers: .command)
                .help("Xem lệnh dọn các mục đã đánh dấu (⌘⌫)")
                .disabled(marked.isEmpty || model.busy)
        }
    }
}

struct TriStateCheckbox: NSViewRepresentable {
    /// nil = một phần.
    let state: Bool?
    let onChange: (Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator, action: #selector(Coordinator.toggled(_:)))
        button.allowsMixedState = true
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.onChange = onChange
        button.state = state == nil ? .mixed : state == true ? .on : .off
        button.isEnabled = isEnabled
    }
    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }
    final class Coordinator: NSObject {
        var onChange: (Bool) -> Void
        init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }
        @objc func toggled(_ sender: NSButton) {
            // Mixed → bấm thì chọn hết; AppKit sẽ chuyển .mixed sang .off nên tự xử lý.
            let next = sender.state != .off
            onChange(next)
        }
    }
}

// MARK: - Results

private struct ResultsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var scope: Scope?
    @State private var filter: ResultFilter = .all
    @State private var query = ""
    @State private var minimum: Int64 = 0
    /// Dòng đang chọn (highlight) — khác với "đánh dấu để dọn" (model.selected).
    @State private var rowSelection: Set<String>
    @State private var showInspector: Bool
    @State private var sortOrder = [KeyPathComparator(\ScanItem.size, order: .reverse)]

    init(initialScope: Scope?, initialFocus: String?) {
        _scope = State(initialValue: initialScope)
        _rowSelection = State(initialValue: initialFocus.map { [$0] } ?? [])
        _showInspector = State(initialValue: initialFocus != nil)
    }
    private var allItems: [ScanItem] { model.latest?.items ?? [] }
    private var filtered: [ScanItem] {
        allItems.filter { item in
            (scope == nil || item.scope == scope)
            && (filter != .safe || item.category == .safe) && (filter != .review || item.category == .review)
            && item.size >= minimum
            && (query.isEmpty || (item.title + item.path + item.tool).localizedCaseInsensitiveContains(query))
        }.sorted(using: sortOrder)
    }
    private var highlighted: [ScanItem] { allItems.filter { rowSelection.contains($0.id) } }

    var body: some View {
        Group {
            if filter == .skipped { skippedList }
            else if filtered.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("Không có mục phù hợp", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("Thử đổi phạm vi hoặc bộ lọc dung lượng."))
                } else { ContentUnavailableView.search(text: query) }
            } else { table }
        }
        .navigationTitle(scope?.title ?? "Tất cả mục")
        .searchable(text: $query, placement: .toolbar, prompt: "Tìm")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Loại", selection: $filter) {
                    ForEach(ResultFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Lọc theo loại dữ liệu")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Phạm vi", selection: $scope) {
                        Text("Mọi phạm vi").tag(Scope?.none)
                        Divider()
                        ForEach([Scope.global, .installed, .project], id: \.self) { Text($0.title).tag(Scope?.some($0)) }
                    }
                    .pickerStyle(.inline)
                    Picker("Dung lượng tối thiểu", selection: $minimum) {
                        Text("Mọi dung lượng").tag(Int64(0))
                        Text("≥ 50 MB").tag(50 * mebibyte)
                        Text("≥ 200 MB").tag(200 * mebibyte)
                        Text("≥ 1 GB").tag(1024 * mebibyte)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Lọc", systemImage: scope == nil && minimum == 0
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .help("Lọc theo phạm vi và dung lượng")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.scan() } label: { Label("Quét lại", systemImage: "arrow.clockwise") }
                    .help("Quét lại máy Mac (⌘R)").disabled(model.busy)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showInspector.toggle() } label: { Label("Chi tiết", systemImage: "sidebar.trailing") }
                    .help(showInspector ? "Ẩn chi tiết" : "Hiện chi tiết")
            }
        }
        .inspector(isPresented: $showInspector) {
            Group {
                if highlighted.count == 1, let item = highlighted.first { ItemInspector(item: item) }
                else if highlighted.count > 1 { MultiInspector(items: highlighted) }
                else {
                    ContentUnavailableView("Không có mục nào được chọn", systemImage: "sidebar.trailing",
                                           description: Text("Chọn một dòng để xem tác động và lệnh dọn."))
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 340, max: 460)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if filter == .skipped {
                StatusBar(text: "\(model.latest?.skipped.count ?? 0) vị trí đã bỏ qua")
            } else {
                CleanActionBar(detail: "Đang hiện \(filtered.count) mục · \(bytes(uniqueBytes(filtered))) · Space để đánh dấu dòng đang chọn")
            }
        }
    }

    private var table: some View {
        Table(filtered, selection: $rowSelection, sortOrder: $sortOrder) {
            TableColumn("") { item in
                Toggle("Đánh dấu để dọn", isOn: Binding(get: { model.selected.contains(item.id) },
                                                       set: { model.toggle(item, checked: $0) }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .disabled(!item.selectable || model.busy)
                    .help(item.selectable ? "Đánh dấu để dọn" : "Mục này không thể dọn tự động")
            }
            .width(22)
            TableColumn("Tên", value: \.title) { item in
                HStack(spacing: 4) {
                    Text(item.title)
                    if item.category == .review {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .help("Cần xem lại tác động trước khi dọn")
                    }
                    if item.isNew { Text("Mới").font(.caption2.weight(.medium)).foregroundStyle(.blue) }
                }
            }
            .width(min: 160, ideal: 220)
            TableColumn("Phạm vi", value: \.scope.title) { Text($0.scope.title).foregroundStyle(.secondary) }
                .width(min: 90, ideal: 120)
            TableColumn("Công cụ", value: \.tool) { Text($0.tool).foregroundStyle(.secondary) }
                .width(min: 60, ideal: 90)
            TableColumn("Đường dẫn", value: \.path) { item in
                Text(displayPath(item.path)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(item.path)
            }
            .width(min: 160, ideal: 280)
            TableColumn("Dung lượng", value: \.size) { item in
                Text(item.sizeText).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 80, ideal: 100)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            let items = allItems.filter { ids.contains($0.id) }
            let markable = items.filter(\.selectable)
            if !markable.isEmpty {
                let allMarked = markable.allSatisfy { model.selected.contains($0.id) }
                Button(allMarked ? "Bỏ đánh dấu" : "Đánh dấu để dọn") { setMarked(markable, !allMarked) }
                    .disabled(model.busy)
                Divider()
            }
            if !items.isEmpty {
                Button("Hiện trong Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(items.map { URL(fileURLWithPath: $0.path) })
                }
                Button("Sao chép đường dẫn") { copy(items.map(\.path).joined(separator: "\n")) }
                Divider()
                Button("Hiện chi tiết") { showInspector = true }
            }
        } primaryAction: { ids in
            NSWorkspace.shared.activateFileViewerSelecting(allItems.filter { ids.contains($0.id) }.map { URL(fileURLWithPath: $0.path) })
        }
        .onKeyPress(.space) {
            // Space đánh dấu/bỏ đánh dấu các dòng đang chọn, như hộp kiểm trong Music.
            let markable = highlighted.filter(\.selectable)
            guard !markable.isEmpty, !model.busy else { return .ignored }
            setMarked(markable, !markable.allSatisfy { model.selected.contains($0.id) })
            return .handled
        }
    }

    private func setMarked(_ items: [ScanItem], _ on: Bool) {
        for item in items { model.toggle(item, checked: on) }
    }

    private var skippedList: some View {
        Group {
            if (model.latest?.skipped ?? []).isEmpty {
                ContentUnavailableView("Không có mục bị bỏ qua", systemImage: "checkmark.circle")
            } else {
                List(model.latest?.skipped ?? []) { item in
                    Label {
                        Text(displayPath(item.path))
                        Text(item.reason)
                    } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                    .contextMenu {
                        Button("Hiện trong Finder") { model.reveal(item.path) }
                        Button("Sao chép đường dẫn") { copy(item.path) }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }
}

/// Inspector khi chọn nhiều dòng, giống Get Info cho nhiều file.
private struct MultiInspector: View {
    let items: [ScanItem]
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let markable = items.filter(\.selectable)
        let marked = markable.filter { model.selected.contains($0.id) }.count
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(items.count) mục").font(.title3.weight(.semibold))
                    Text(bytes(uniqueBytes(items))).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                }
                .padding(.vertical, 4)
                LabeledContent("Có thể dọn", value: "\(markable.count)")
                LabeledContent("Đã đánh dấu", value: "\(marked)")
                LabeledContent("Cần xem lại", value: "\(items.filter { $0.category == .review }.count)")
            }
            .monospacedDigit()
            Section {
                Toggle("Đánh dấu tất cả để dọn", isOn: Binding(
                    get: { !markable.isEmpty && marked == markable.count },
                    set: { on in for item in markable { model.toggle(item, checked: on) } }))
                    .disabled(markable.isEmpty || model.busy)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ItemInspector: View {
    let item: ScanItem
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let isSelected = model.selected.contains(item.id)
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.title3.weight(.semibold))
                    Text(item.sizeText).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                    HStack(spacing: 6) {
                        Tag(text: item.category == .safe ? "Có thể tạo lại" : "Cần xem lại",
                            color: item.category == .safe ? .secondary : .orange)
                        if item.delta >= mebibyte { Tag(text: "Tăng +" + bytes(item.delta), color: .orange) }
                        else if item.isNew { Tag(text: "Mới", color: .blue) }
                    }
                }
                .padding(.vertical, 4)
                if item.selectable {
                    Toggle("Đánh dấu để dọn", isOn: Binding(get: { isSelected }, set: { model.toggle(item, checked: $0) }))
                        .disabled(model.busy)
                } else {
                    Label(item.clean.kind == .guide ? "Cần dọn bằng công cụ đã tạo ra mục này; xem hướng dẫn bên dưới." : "Chưa có cách dọn an toàn cho mục này.",
                          systemImage: "info.circle").foregroundStyle(.secondary)
                }
                if item.partialSize == true {
                    Label("Có thư mục con không đọc được, dung lượng thực có thể lớn hơn.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            Section("Tác động khi dọn") {
                Text(.init(item.impact)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("Thông tin") {
                LabeledContent("Công cụ", value: item.tool)
                LabeledContent("Phạm vi", value: item.scope.title)
                LabeledContent("Cách dọn", value: item.clean.kind.title)
                LabeledContent("Lần quét trước", value: item.previousSize.map(bytes) ?? "—")
                LabeledContent("Sửa gần nhất", value: item.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Không xác định")
            }
            Section {
                CodeText(text: item.path)
                HStack {
                    Button("Hiện trong Finder") { model.reveal(item.path) }
                    Button("Sao chép") { copy(item.path) }
                }
            } header: { Text("Đường dẫn") }
            Section(item.clean.kind == .official ? "Lệnh của công cụ" : item.selectable ? "Thao tác" : "Hướng dẫn") {
                CodeText(text: (item.clean.cwd.map { "cd " + shellQuote($0) + " && " } ?? "") + item.clean.command)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - History

private struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    let openSmartScan: () -> Void
    @State private var selection = Set<UUID>()
    @State private var sortOrder = [KeyPathComparator(\ScanResult.date, order: .reverse)]
    var body: some View {
        Group {
            if model.history.isEmpty {
                ContentUnavailableView {
                    Label("Chưa có lượt quét", systemImage: "clock")
                } description: {
                    Text("Kết quả sẽ được lưu trên máy sau lần quét đầu tiên.")
                } actions: {
                    Button("Mở Smart Scan", action: openSmartScan)
                }
            } else {
                Table(model.history.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Thời gian", value: \.date) { Text($0.date.formatted(date: .abbreviated, time: .shortened)) }
                    TableColumn("Số mục", value: \.items.count) { Text("\($0.items.count)").monospacedDigit() }.width(70)
                    TableColumn("Thư mục đã duyệt", value: \.visited) {
                        Text("\($0.visited)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .width(120)
                    TableColumn("Dung lượng", value: \.total) { scan in
                        Text(bytes(scan.total)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(110)
                }
            }
        }
        .navigationTitle("Lịch sử quét")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar(text: "\(model.history.count) lượt quét · lưu tối đa \(UserDefaults.standard.object(forKey: AppModel.historyLimitKey) as? Int ?? HistoryStore.defaultLimit) lượt trên máy này")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.reveal(model.storage.directory.appendingPathComponent("history.json").path) } label: {
                    Label("Hiện trong Finder", systemImage: "folder")
                }
                .help("Hiện file lịch sử trong Finder")
            }
        }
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
                    Text(model.running ? "Đang dọn dẹp" : model.finished ? "Kết quả dọn dẹp" : "Xem trước script dọn dẹp")
                        .font(.title2.weight(.semibold))
                    Text("\(plan.items.count) mục · \(bytes(plan.total)) · \(plan.steps) bước")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                if model.running { ProgressView().controlSize(.small) }
            }
            if model.finished {
                Label(model.exitCode == 0 ? "Hoàn tất. Đang cập nhật kết quả quét." : "Có bước lỗi. Kiểm tra log trước khi thử lại.",
                      systemImage: model.exitCode == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(model.exitCode == 0 ? .green : .orange)
            }
            if let error = model.error {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            }
            GroupBox {
                ScrollView([.vertical, .horizontal]) {
                    Text(showsLog ? (model.output.isEmpty ? "Đang chờ output…" : model.output) : plan.content)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(6)
                }
                .defaultScrollAnchor(showsLog ? .bottom : .top)
            } label: {
                Text(showsLog ? "cleanup.log" : "cleanup.sh").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Text("Lệnh clean có thể dọn thêm output liên quan của công cụ. Hãy đóng dự án và công cụ liên quan trước khi chạy.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if let url = model.scriptURL { Button("Hiện script trong Finder") { model.reveal(url.path) } }
                Button("Sao chép") { copy(showsLog ? model.output : plan.content) }
                Spacer()
                Button(model.finished ? "Xong" : "Đóng") { model.plan = nil }
                    .keyboardShortcut(.cancelAction).disabled(model.running)
                if !model.finished {
                    Button("Chạy dọn dẹp…") { confirming = true }
                        .keyboardShortcut(.defaultAction).disabled(model.busy)
                }
            }
        }
        .padding(20)
        .frame(width: 820, height: 640)
        .confirmationDialog("Chạy \(plan.steps) bước dọn dẹp?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Dọn dẹp", role: .destructive) { model.execute() }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Dữ liệu đã xóa không thể hoàn tác. Đóng công cụ và dự án liên quan trước khi chạy.") }
    }
}

// MARK: - Shared bits

struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct CodeText: View {
    let text: String
    var body: some View {
        Text(text).font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }
}

func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

// MARK: - Settings

/// Trang Cài đặt trong sidebar, bố cục giống System Settings: một Form nhóm, mỗi nhóm một chủ đề.
/// ⌘, và nút bánh răng trên thanh menu đều mở trang này thay vì một cửa sổ riêng.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("appearanceMode") private var appearance: AppAppearance = .system
    @AppStorage(AppModel.reopenLastKey) private var reopenLast = false
    @AppStorage(binarySizesKey) private var binarySizes = false
    @AppStorage(AppModel.menuBarKey) private var showMenuBar = true
    @AppStorage(AppModel.bounceKey) private var bounce = true
    @AppStorage(AppModel.deepScanKey) private var deepScan = false
    @AppStorage(AppModel.historyLimitKey) private var historyLimit = HistoryStore.defaultLimit
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                Picker("Giao diện", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                Picker("Khi mở Deep Clean", selection: $reopenLast) {
                    Text("Màn hình bắt đầu").tag(false)
                    Text("Kết quả quét gần nhất").tag(true)
                }
                Picker(selection: $binarySizes) {
                    Text("Thập phân — như Finder").tag(false)
                    Text("Nhị phân — 1 GB = 1024 MB").tag(true)
                } label: {
                    Text("Đơn vị dung lượng")
                    Text("Finder và Cài đặt hệ thống dùng thập phân (1 GB = 1000 MB).")
                }
            } header: {
                SettingsHeader(title: "Chung", symbol: "gearshape.fill", color: .gray)
            }

            Section {
                Toggle(isOn: $showMenuBar) {
                    Text("Hiện Deep Clean trên thanh menu")
                    Text("Theo dõi dung lượng, sức khỏe ổ đĩa, bộ nhớ, swap và quét nhanh. Đóng cửa sổ chính không thoát app.")
                }
                Toggle(isOn: $bounce) {
                    Text("Nảy biểu tượng trên Dock khi quét xong")
                    Text("Chỉ khi bạn đang dùng ứng dụng khác.")
                }
            } header: {
                SettingsHeader(title: "Thanh menu & thông báo", symbol: "menubar.rectangle", color: .blue)
            }

            Section {
                Toggle(isOn: $deepScan) {
                    Text("Quét chuyên sâu")
                    Text("Thêm vị trí ngoài home: bản cập nhật dở dang trong $TMPDIR và bộ cài macOS.")
                }
            } header: {
                SettingsHeader(title: "Quét", symbol: "magnifyingglass", color: .indigo)
            }

            Section {
                Picker("Giữ lại", selection: $historyLimit) {
                    ForEach([10, 30, 100], id: \.self) { Text("\($0) lượt quét gần nhất").tag($0) }
                }
                LabeledContent("Đã lưu") {
                    HStack {
                        Text("\(model.history.count) lượt").foregroundStyle(.secondary).monospacedDigit()
                        Button("Xóa lịch sử…", role: .destructive) { confirmClear = true }
                            .disabled(model.history.isEmpty || model.busy)
                    }
                }
                LabeledContent("Dữ liệu ứng dụng") {
                    Button("Hiện trong Finder") { model.reveal(model.storage.directory.path) }
                }
            } header: {
                SettingsHeader(title: "Lịch sử & dữ liệu", symbol: "clock.arrow.circlepath", color: .orange)
            } footer: {
                Text("Lịch sử quét, script dọn dẹp và nhật ký gỡ cài đặt chỉ lưu trên máy này, trong Application Support › Deep Clean.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Cài đặt")
        .confirmationDialog("Xóa toàn bộ lịch sử quét?", isPresented: $confirmClear) {
            Button("Xóa lịch sử", role: .destructive) { model.clearHistory() }
        } message: {
            Text("\(model.history.count) lượt quét sẽ bị xóa khỏi máy này và không thể khôi phục. Dữ liệu trên ổ đĩa không bị ảnh hưởng.")
        }
    }
}

/// Tiêu đề nhóm kiểu System Settings: biểu tượng trắng trên ô màu bo góc.
private struct SettingsHeader: View {
    let title: String
    let symbol: String
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text(title)
        }
    }
}
