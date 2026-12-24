import SwiftUI
import AppKit
import DeepCleanCore

// Giao diện bản native: chỉ dùng SwiftUI và AppKit của hệ thống, không thư viện ngoài.
// Shell (App/DeepCleanApp.swift) trông đợi các kiểu cùng tên ở mỗi bản giao diện:
// ContentView, MenuBarView, MenuBarLabel, ScriptPreview, UninstallReviewView.

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var catalogOwner = ApplicationsModel()
    @State private var sidebar: SidebarItem? = .smartScan
    @State private var path: [ScanRoute] = []

    /// Dùng cho ảnh chụp giao diện (--render-preview): mở sẵn một trang với dữ liệu mẫu.
    private let previewPage: String?
    private let previewCatalog: ApplicationsModel?
    private let previewFocused: String?

    init(previewPage: String? = nil, catalog: ApplicationsModel? = nil, previewFocused: String? = nil) {
        self.previewPage = previewPage
        self.previewCatalog = catalog
        self.previewFocused = previewFocused
    }

    private var catalog: ApplicationsModel { previewCatalog ?? catalogOwner }

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $sidebar) { item in
                NavigationLink(value: item) {
                    Label(item.title, systemImage: item.systemImage)
                }
                .badge(badge(for: item))
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            NavigationStack(path: $path) {
                page
                    .navigationDestination(for: ScanRoute.self) { route in
                        if case let .results(scope) = route {
                            ResultsView(scope: scope, focused: previewFocused)
                        }
                    }
            }
        }
        .onAppear(perform: applyPreview)
        .task { await runNavigationTestIfRequested() }
        .onChange(of: model.requestedSidebar, initial: true) { _, item in
            guard let item else { return }
            // Về gốc của tab được yêu cầu: tránh giữ lại trang kết quả của lần trước.
            sidebar = item
            path = []
            model.requestedSidebar = nil
        }
        .focusedSceneValue(\.sidebarSelection, $sidebar)
        .alert("Đã xảy ra lỗi", isPresented: Binding(get: { model.error != nil && model.plan == nil },
                                                     set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        .sheet(item: $model.plan) { plan in
            ScriptPreview(plan: plan).environmentObject(model)
        }
    }

    @ViewBuilder private var page: some View {
        switch sidebar ?? .smartScan {
        case .smartScan: SmartScanView(openResults: { scope in path = [.results(scope)] })
        case .applications: ApplicationsView(catalog: catalog)
        case .memory: MemoryView(memoryModel: AppSession.memory)
        case .network: NetworkView(network: AppSession.network)
        case .history: HistoryView()
        case .settings: SettingsView()
        }
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .smartScan: return model.selected.count
        case .applications: return catalog.selected.count
        default: return 0
        }
    }

    /// Kiểm thử điều hướng thật trong cửa sổ: --ui-test-navigation đi qua mọi trang rồi thoát.
    private func runNavigationTestIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("--ui-test-navigation") else { return }
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                            reason: "UI test")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        NSApp.activate()
        try? await Task.sleep(for: .seconds(1)); model.show()
        for scope in [Scope.global, nil, .project] {
            try? await Task.sleep(for: .seconds(1)); path = [.results(scope)]
            try? await Task.sleep(for: .seconds(1)); path = []
        }
        try? await Task.sleep(for: .seconds(1)); model.resetScan()
        try? await Task.sleep(for: .seconds(1)); sidebar = .applications
        try? await Task.sleep(for: .seconds(1)); sidebar = .memory
        try? await Task.sleep(for: .seconds(1)); sidebar = .network
        try? await Task.sleep(for: .seconds(1)); model.requestedSidebar = .settings
        try? await Task.sleep(for: .seconds(1))
        guard sidebar == .settings else { print("FAIL: settings request was not routed"); exit(1) }
        sidebar = .history
        try? await Task.sleep(for: .seconds(1)); sidebar = .smartScan
        try? await Task.sleep(for: .seconds(1))
        print("PASS: UI navigation test finished without crashing"); exit(0)
    }

    private func applyPreview() {
        guard let previewPage else { return }
        switch previewPage {
        case "applications": sidebar = .applications
        case "memory": sidebar = .memory
        case "network": sidebar = .network
        case "history": sidebar = .history
        case "settings": sidebar = .settings
        case "results", "inspector": sidebar = .smartScan; path = [.results(nil)]
        default: sidebar = .smartScan
        }
    }
}

// MARK: - Khung trang

/// Tiêu đề trang, nút thao tác bên phải, nội dung cuộn — thay cho PhxPageHeader của bản Photonix.
/// Như Text: chuỗi viết thẳng được dịch, biến String (đã dịch sẵn) hiện nguyên văn.
struct Page<Actions: View, Content: View>: View {
    let title: Text
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder actions: () -> Actions = { EmptyView() },
         @ViewBuilder content: () -> Content) {
        self.title = Text(title); self.actions = actions(); self.content = content()
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, @ViewBuilder actions: () -> Actions = { EmptyView() },
                            @ViewBuilder content: () -> Content) {
        self.title = Text(title); self.actions = actions(); self.content = content()
    }

    var body: some View {
        content
            .navigationTitle(title)
            .toolbar { ToolbarItemGroup(placement: .primaryAction) { actions } }
    }
}

/// Dòng nhãn – giá trị, canh số theo cột phải.
struct InfoRow: View {
    let label: LocalizedStringKey
    let value: String
    var body: some View {
        LabeledContent(label) { Text(value).monospacedDigit() }
    }
}
