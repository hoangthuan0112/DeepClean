import SwiftUI
import AppKit
import DeepCleanCore

enum AppAppearance: String, CaseIterable, Identifiable {
    case light, dark, system
    var id: String { rawValue }
    var title: String {
        switch self { case .light: return String(localized: "Sáng"); case .dark: return String(localized: "Tối"); case .system: return String(localized: "Hệ thống") }
    }
    var description: String {
        switch self {
        case .light: return String(localized: "Luôn dùng giao diện sáng.")
        case .dark: return String(localized: "Luôn dùng giao diện tối.")
        case .system: return String(localized: "Tự thay đổi theo giao diện macOS.")
        }
    }
    @MainActor func applyToApplication() {
        switch self {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }
}

private struct AppAppearanceModifier: ViewModifier {
    let appearance: AppAppearance
    func body(content: Content) -> some View {
        // NSApp.appearance áp dụng cho mọi cửa sổ, sheet và hộp thoại; nil = theo macOS.
        content.onChange(of: appearance, initial: true) { _, mode in mode.applyToApplication() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowObservers: [NSObjectProtocol] = []
    /// macOS mở app lúc đăng nhập (Cài đặt › Mở cùng macOS): chỉ chạy trên thanh menu,
    /// không hiện cửa sổ hay biểu tượng Dock. `--login-item` giả lập trường hợp này để thử.
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
            || ProcessInfo.processInfo.arguments.contains("--login-item")
        if launchedAtLogin { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let stored = UserDefaults.standard.string(forKey: "appearanceMode").flatMap(AppAppearance.init(rawValue:)) ?? .system
        stored.applyToApplication()
        if launchedAtLogin {
            // Scene Window của SwiftUI luôn mở lúc khởi động (macOS 14 chưa có
            // defaultLaunchBehavior), nên cất nó đi ngay khi nó xuất hiện.
            closeMainWindows()
            DispatchQueue.main.async { self.closeMainWindows() }
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        // Khởi động Sparkle ngay lúc mở app và báo bằng bong bóng khi tải xong bản mới.
        UpdateCallout.shared.start()
        AppSession.network.start()

        let center = NotificationCenter.default
        windowObservers.append(
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
                guard let self, let window = note.object as? NSWindow, self.isMainAppWindow(window) else { return }
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
            }
        )
        windowObservers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
                guard let self, let closing = note.object as? NSWindow, self.isMainAppWindow(closing) else { return }
                DispatchQueue.main.async {
                    let hasVisibleWindow = NSApp.windows.contains { $0 !== closing && $0.isVisible && self.isMainAppWindow($0) }
                    if !hasVisibleWindow && NSApp.activationPolicy() != .accessory {
                        NSApp.setActivationPolicy(.accessory)
                    }
                }
            }
        )
    }

    private func closeMainWindows() {
        for window in NSApp.windows where isMainAppWindow(window) && window.isVisible { window.close() }
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    }

    private func isMainAppWindow(_ window: NSWindow) -> Bool {
        window.level == .normal && window.styleMask.contains(.titled)
    }

    /// Luôn giữ app chạy trên thanh menu khi đóng cửa sổ chính.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppSession.model.running || AppSession.model.managingApplications else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = AppSession.model.managingApplications ? String(localized: "Đang xử lý ứng dụng") : String(localized: "Đang chạy dọn dẹp")
        alert.informativeText = String(localized: "Hãy đợi tác vụ hoàn tất trước khi thoát để lưu đầy đủ kết quả.")
        alert.addButton(withTitle: String(localized: "Tiếp tục đợi"))
        alert.runModal()
        return .terminateCancel
    }
}
@MainActor enum AppSession {
    static let model = AppModel()
    static let applications = ApplicationsModel()
    static let memory = MemoryModel()
    static let network = NetworkModel()
}

@main
struct DeepCleanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppSession.model
    @AppStorage("appearanceMode") private var appearance: AppAppearance = .system
    init() {
        AppLanguage.prepare()
        if ProcessInfo.processInfo.arguments.contains("--render-preview") {
            do { try Self.renderPreviews(); exit(0) }
            catch { fputs("Preview render failed: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        if ProcessInfo.processInfo.arguments.contains("--self-check") {
            do {
                try Self.checkAppearance()
                let resetModel = AppModel()
                resetModel.loadPreview()
                let savedHistory = resetModel.history.map(\.id)
                resetModel.selected = ["preview-selection"]
                resetModel.scanning = true
                resetModel.resetScan()
                guard resetModel.latest != nil else { throw CocoaError(.validationMissingMandatoryProperty) }
                resetModel.scanning = false
                resetModel.resetScan()
                guard resetModel.latest == nil, resetModel.selected.isEmpty,
                      resetModel.history.map(\.id) == savedHistory else { throw CocoaError(.validationMissingMandatoryProperty) }
                print("PASS: logo reset clears the active scan and selection, preserves history and leaves a running scan intact.")
                _ = try DeepCleanCore.Scanner()
                guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                      NSImage(contentsOf: iconURL) != nil,
                      NSImage(systemSymbolName: "sparkle.magnifyingglass", accessibilityDescription: nil) != nil else {
                    throw CocoaError(.fileNoSuchFile)
                }
                print("PASS: native rules, app icon and SF Symbols load; no third-party UI resources required.")
                let system = SystemSnapshot.read()
                guard system.memoryTotal > 0, system.memoryUsed > 0, system.disk != nil else { throw CocoaError(.featureUnsupported) }
                let health = DiskHealth.read()
                print("PASS: menu bar metrics read — disk \(Int((system.disk?.usedFraction ?? 0) * 100))%, memory \(bytes(system.memoryUsed))/\(bytes(system.memoryTotal)), swap \(bytes(system.swapUsed)), pressure \(system.pressure), SMART \(health?.smart ?? "n/a") (\(health?.model ?? "?")).")
                // Máy CI không cho ping ra ngoài, nên phần mạng chỉ in ra chứ không đánh trượt.
                if let path = NetworkPath.current() {
                    let hops = NetworkHops.discover(path), replies = Ping.send(hops.requests)
                    print("INFO: network \(path.interface) router \(hops.router), middle \(hops.middle.map { "\($0.address)\($0.isProvider ? " (provider)" : "")" } ?? "none"), internet \(hops.internet); ping \(replies.map { $0.map { String(format: "%.1f ms", $0.milliseconds) } ?? "lost" }.joined(separator: " / ")); signal \(wifiSignal(path.interface).map { "\($0) dBm" } ?? "wired"); counters \(InterfaceCounters.read(path.interface).map { "\(bytes(Int64(clamping: $0.received))) in" } ?? "n/a").")
                }
                let inventory = try ApplicationInventory.scan(ownPath: Bundle.main.bundleURL.path)
                print("PASS: installed application inventory read \(inventory.applications.count) bundles (\(inventory.skipped.count) inaccessible locations); no files changed.")
                exit(0)
            } catch {
                fputs("Bundle self-check failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
    }
    @MainActor private static func checkAppearance() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let original = app.appearance
        defer { app.appearance = original }
        app.appearance = nil
        let systemName = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let state = AppearanceCheckState()
        let host = NSHostingView(rootView: AppearanceCheckRoot(state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        }
        for mode in [AppAppearance.light, .system, .dark, .system] {
            state.mode = mode
            settle()
            let expected: NSAppearance.Name? = mode == .system ? systemName : mode == .dark ? .darkAqua : .aqua
            guard window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected,
                  state.scheme == (expected == .darkAqua ? .dark : .light),
                  mode != .system || (app.appearance == nil && window.appearance == nil) else {
                throw NSError(domain: "DeepClean.Appearance", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Appearance transition failed: \(mode.rawValue)"])
            }
        }
        // Simulate inherited appearance changes without changing macOS settings.
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: name)
            settle()
            guard state.scheme == (name == .darkAqua ? .dark : .light) else {
                throw NSError(domain: "DeepClean.Appearance", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "System appearance update did not reach SwiftUI"])
            }
        }
        print("PASS: Light → System, Dark → System and inherited appearance changes reach SwiftUI; no system preferences changed.")
    }
    /// Offscreen renders of our own view hierarchy; never captures the user's screen.
    @MainActor private static func renderPreviews() throws {
        let compact = ProcessInfo.processInfo.arguments.contains("--compact")
        let width: CGFloat = compact ? 980 : 1220, height: CGFloat = compact ? 680 : 760
        let directory = URL(fileURLWithPath: "/private/tmp/deep-clean-ui-preview" + (compact ? "/compact" : ""), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.prohibited)
        let apps = try ApplicationInventory.scan(ownPath: Bundle.main.bundleURL.path).applications
        var measured: [String: Int64] = [:]
        for app in apps.prefix(8) { if let size = ApplicationInventory.bundleBytes(at: app.path) { measured[app.id] = size } }
        let catalog = ApplicationsModel(previewApplications: apps, previewSizes: measured)
        let fixture = URL(fileURLWithPath: physicalPath("/private/tmp") + "/deep-clean-ui-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture.appendingPathComponent("Applications/Preview Editor.app/Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "dev.deepclean.preview", "CFBundleName": "Preview Editor"], format: .xml, options: 0)
        try plist.write(to: fixture.appendingPathComponent("Applications/Preview Editor.app/Contents/Info.plist"))
        let cache = fixture.appendingPathComponent("Library/Caches/dev.deepclean.preview")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8192).write(to: cache.appendingPathComponent("preview.cache"))
        let fixtureApps = try ApplicationInventory.scan(roots: [fixture.path + "/Applications"], home: fixture.path).applications
        let uninstall = try UninstallPlan.prepare(applications: fixtureApps, allApplications: fixtureApps, home: fixture.path)
        let uninstallCatalog = ApplicationsModel(previewApplications: fixtureApps)
        uninstallCatalog.selectedArtifacts = Set(uninstall.artifacts.filter(\.selectedByDefault).map(\.id))
        let cleanup = try CleanupPlan(items: [
            .init(ruleID: "preview", title: "Preview cache", tool: "preview", path: cache.path, scope: .global, category: .safe,
                  impact: "Fixture kiểm tra UI.", clean: .init(kind: .manual, command: "rm -rf -- " + shellQuote(cache.path)), size: 8192)
        ], home: fixture.path)
        let pages = ["idle", "start", "smartScan", "progress", "results", "inspector", "applications", "memory", "network", "history", "settings", "menubar", "script", "uninstall"]
        for dark in [false, true] {
            for page in pages {
                let model = AppModel()
                model.loadPreview()
                if page == "idle" { model.history = []; model.resetScan() }
                if page == "start" { model.resetScan() }
                if page == "progress" {
                    model.scanning = true
                    model.progress = .init("Đo ~/Library/Caches/Google/Chrome/Default/Cache/Cache_Data — đường dẫn dài để kiểm tra layout",
                                           visited: 2430, found: 37, fraction: 0.36, phase: .sizing,
                                           counts: [.global: 18, .installed: 6, .project: 13], measuredBytes: 8_725_430_272)
                }
                let content: AnyView
                let renderWidth: CGFloat, renderHeight: CGFloat
                if page == "script" {
                    content = AnyView(ScriptPreview(plan: cleanup))
                    renderWidth = 820; renderHeight = 640
                } else if page == "uninstall" {
                    content = AnyView(UninstallReviewView(catalog: uninstallCatalog, plan: uninstall))
                    renderWidth = 820; renderHeight = 640
                } else {
                    content = page == "menubar" ? AnyView(MenuBarView()) : AnyView(ContentView(previewPage: page, catalog: catalog,
                                                  previewFocused: page == "inspector" ? model.latest?.items.first?.id : nil))
                    // Popover tự quyết bề rộng (bản Photonix nở thêm cột khi có ổ gắn ngoài).
                    let fitting = NSHostingView(rootView: content.environmentObject(model)).fittingSize
                    renderWidth = page == "menubar" ? max(332, fitting.width) : width
                    renderHeight = page == "menubar"
                        ? NSHostingView(rootView: content.environmentObject(model).frame(width: renderWidth)).fittingSize.height
                        : height
                }
                let root = content.environmentObject(model)
                    .preferredColorScheme(dark ? .dark : .light)
                    .frame(width: renderWidth, height: renderHeight)
                let host = NSHostingView(rootView: root)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: renderWidth, height: renderHeight),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: renderWidth, height: renderHeight)
                host.layoutSubtreeIfNeeded()
                // Đợi hết hiệu ứng xuất hiện (micro-viz Photonix vẽ dần trong 1,5 s) để ảnh giống app thật.
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.7))
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: directory.appendingPathComponent("\(page)-\(dark ? "dark" : "light").png"))
                window.contentView = nil
                window.close()
            }
        }
        // Chữ cạnh biểu tượng trên thanh menu, theo các mục đang bật (-menuBarNetworkSpeed YES…).
        let label = MenuBarStatus.image(icon: MenuBarStatus.symbol("magnifyingglass"), network: AppSession.network)
        if let bitmap = label.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
           let png = bitmap.representation(using: .png, properties: [:]) {
            try png.write(to: directory.appendingPathComponent("menubar-label.png"))
        }
        print("PASS: rendered \(pages.count * 2) native UI previews to \(directory.path)")
    }
    var body: some Scene {
        Window("Deep Clean", id: "main") {
            ContentView().environmentObject(model)
                .modifier(AppAppearanceModifier(appearance: appearance))
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            NavigationCommands()
            SettingsCommand(model: model)
            CommandGroup(replacing: .newItem) {
                Button("Quét máy Mac") { model.scan() }.keyboardShortcut("r").disabled(model.busy)
                Button("Quét thư mục…") { model.chooseFolder() }.keyboardShortcut("o").disabled(model.busy)
                Button("Dừng quét") { model.cancelScan() }.keyboardShortcut(".").disabled(!model.scanning)
                Divider()
                Button("Dọn các mục đã đánh dấu…") { model.prepare() }
                    .disabled(model.selectedItems.isEmpty || model.busy)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Bỏ đánh dấu tất cả") { model.selected.removeAll() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(model.selected.isEmpty || model.busy)
            }
        }
        MenuBarExtra {
            MenuBarView().environmentObject(model)
                .modifier(AppAppearanceModifier(appearance: appearance))
        } label: {
            MenuBarLabel(model: model, network: AppSession.network)
        }
        .menuBarExtraStyle(.window)
    }
}

/// "Cài đặt…" (⌘,) trong menu ứng dụng mở trang Cài đặt trên sidebar của cửa sổ chính.
private struct SettingsCommand: Commands {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Cài đặt…") {
                model.requestedSidebar = .settings
                openWindow(id: "main")
                NSApp.activate()
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}

/// Menu Hiển thị: chuyển trang sidebar bằng ⌘1…⌘6 như Mail, Notes.
private struct NavigationCommands: Commands {
    @FocusedBinding(\.sidebarSelection) private var sidebar
    var body: some Commands {
        CommandGroup(before: .sidebar) {
            ForEach(Array(SidebarItem.allCases.enumerated()), id: \.element) { index, item in
                Button(item.title) { sidebar = item }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .disabled(sidebar == nil)
            }
            Divider()
        }
    }
}

private final class AppearanceCheckState: ObservableObject {
    @Published var mode: AppAppearance = .light
    var scheme: ColorScheme?
}

private struct AppearanceCheckRoot: View {
    @ObservedObject var state: AppearanceCheckState
    var body: some View {
        AppearanceCheckProbe(state: state)
            .modifier(AppAppearanceModifier(appearance: state.mode))
    }
}

private struct AppearanceCheckProbe: View {
    let state: AppearanceCheckState
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Color.clear.onChange(of: scheme, initial: true) { _, value in state.scheme = value }
    }
}
