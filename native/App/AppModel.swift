import SwiftUI
import AppKit
import DeepCleanCore

@MainActor
final class AppModel: ObservableObject {
    @Published var history: [ScanResult] = []
    @Published private(set) var latest: ScanResult?
    @Published var selected: Set<String> = []
    @Published var scanning = false
    @Published var running = false
    @Published var managingApplications = false
    @Published var progress = ScanProgress(String(localized: "Sẵn sàng"))
    @Published var error: String?
    @Published var plan: CleanupPlan?
    @Published var scriptURL: URL?
    @Published var output = ""
    @Published var exitCode: Int32?
    @Published var finished = false
    /// Trang sidebar cần mở từ menu lệnh hoặc thanh menu; ContentView đọc rồi đặt lại nil.
    @Published var requestedSidebar: SidebarItem?
    private var scanTask: Task<ScanResult, Error>?
    let storage = HistoryStore(directory: AppModel.storageDirectory)
    /// Thư mục dữ liệu lấy theo tên app, nên bản thử nghiệm "Deep Clean Dev" có
    /// lịch sử quét, script và nhật ký gỡ cài đặt riêng, không ghi đè bản phát
    /// hành. UserDefaults đã tách sẵn vì hai bản khác định danh.
    static var storageDirectory: URL {
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Deep Clean"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name.isEmpty ? "Deep Clean" : name, isDirectory: true)
    }
    /// Quét chuyên sâu: thêm quy tắc ngoài home ($TMPDIR, /Applications). Mặc định tắt.
    static let deepScanKey = "deepScan"
    /// Quét cả Desktop, Documents và Downloads. Mặc định tắt vì macOS sẽ hỏi quyền truy cập.
    static let scanPromptFoldersKey = "scanPromptFolders"
    static let historyLimitKey = "historyLimit"
    static let bounceKey = "bounceWhenDone"
    static let reopenLastKey = "reopenLastResult"
    static let menuBarKey = "showMenuBar"
    var selectedItems: [ScanItem] { latest?.items.filter { selected.contains($0.id) } ?? [] }
    var busy: Bool { scanning || running || managingApplications }
    var scriptsDirectory: URL { storage.directory.appendingPathComponent("scripts", isDirectory: true) }

    init() {
        do { history = try storage.load() } catch { self.error = String(localized: "Không đọc được lịch sử: \(error.localizedDescription)") }
        // Mặc định mở vào màn hình trước khi quét; Cài đặt › Chung có thể chọn mở lại kết quả gần nhất.
        if UserDefaults.standard.bool(forKey: AppModel.reopenLastKey) { latest = history.last }
        if ProcessInfo.processInfo.arguments.contains("--preview") { loadPreview() }
    }
    func resetScan() {
        guard !busy else { return }
        latest = nil
        selected.removeAll()
        progress = .init(String(localized: "Sẵn sàng"))
        error = nil; plan = nil; scriptURL = nil
        output = ""; exitCode = nil; finished = false
    }
    /// Mở lại một kết quả đã lưu (mặc định là lần gần nhất) mà không cần quét lại.
    func show(_ result: ScanResult? = nil) {
        guard !busy, let result = result ?? history.last else { return }
        latest = result
        selected.formIntersection(Set(result.items.filter(\.selectable).map(\.id)))
    }
    func clearHistory() {
        guard !busy else { return }
        do { try storage.clear(); history = []; latest = nil; selected.removeAll() }
        catch { self.error = String(localized: "Không xóa được lịch sử: \(error.localizedDescription)") }
    }
    func scan(roots: [URL]? = nil, includeGlobal: Bool = true) {
        guard !busy else { return }
        scanning = true; error = nil; progress = .init(String(localized: "Đang chuẩn bị…"))
        let deep = includeGlobal && UserDefaults.standard.bool(forKey: AppModel.deepScanKey)
        let promptFolders = roots == nil && UserDefaults.standard.bool(forKey: AppModel.scanPromptFoldersKey)
        let configuration = ScanConfiguration(roots: roots, includeGlobal: includeGlobal, deepScan: deep, includePromptFolders: promptFolders)
        let onProgress: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.progress = progress }
        }
        let worker = Task.detached(priority: .userInitiated) {
            let scanner = try Scanner(configuration: configuration, onProgress: onProgress)
            return try scanner.scan()
        }
        scanTask = worker
        Task {
            defer { scanning = false; scanTask = nil }
            do {
                let result = try await worker.value
                try Task.checkCancellation()
                let limit = UserDefaults.standard.object(forKey: AppModel.historyLimitKey) as? Int ?? HistoryStore.defaultLimit
                latest = result
                // Lưu lịch sử chỉ là phụ: ổ đầy thì vẫn hiện kết quả để người dùng dọn được.
                do { history = try storage.record(result, limit: limit) }
                catch {
                    history = Array((history + [HistoryStore.comparing(result, to: history.last)]).suffix(max(1, limit)))
                    self.error = String(localized: "Không lưu được lịch sử quét (có thể ổ đĩa đã đầy). Kết quả vẫn dùng được — bạn cứ chọn mục và dọn dẹp bình thường.")
                }
                // Báo qua Dock khi quét xong lúc người dùng đang ở app khác.
                if !NSApp.isActive, UserDefaults.standard.object(forKey: AppModel.bounceKey) as? Bool ?? true {
                    NSApp.requestUserAttention(.informationalRequest)
                }
                selected.formIntersection(Set(result.items.filter(\.selectable).map(\.id)))
            } catch is CancellationError { progress = .init(String(localized: "Đã dừng quét")) }
            catch { self.error = error.localizedDescription }
        }
    }
    func cancelScan() { scanTask?.cancel(); progress = .init(String(localized: "Đang dừng sau tác vụ hiện tại…")) }
    func chooseFolder() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = String(localized: "Chọn thư mục dự án để quét")
        if panel.runModal() == .OK { scan(roots: panel.urls, includeGlobal: false) }
    }
    /// Các mục "có thể tạo lại" (an toàn) trong kết quả hiện tại.
    var regenerableIDs: Set<String> { Set(latest?.items.filter { $0.selectable && $0.category == .safe }.map(\.id) ?? []) }
    func markRegenerable() { guard !busy else { return }; selected.formUnion(regenerableIDs) }
    func toggle(_ item: ScanItem, checked: Bool) {
        guard item.selectable, !busy else { return }
        if checked { selected.insert(item.id) } else { selected.remove(item.id) }
    }
    func prepare() {
        guard !busy else { return }
        do {
            let next = try CleanupPlan(items: selectedItems)
            // Không ghi được script (ổ đầy) thì vẫn cho dọn: execute() chạy thẳng nội dung.
            scriptURL = try? next.save(to: scriptsDirectory)
            output = ""; exitCode = nil; finished = false; plan = next
        } catch { self.error = error.localizedDescription }
    }
    func execute() {
        guard !busy, let plan else { return }
        running = true; output = ""; error = nil; finished = false
        let directory = scriptsDirectory
        Task {
            do {
                let onOutput: @Sendable (String) -> Void = { [weak self] chunk in
                    Task { @MainActor in
                        guard let self else { return }
                        self.output += chunk
                        if self.output.count > 500_000 { self.output = String(self.output.suffix(500_000)) }
                    }
                }
                let result = try await Task.detached(priority: .userInitiated) {
                    try plan.run(in: directory, onOutput: onOutput)
                }.value
                output = String(result.output.suffix(500_000)); exitCode = result.code
            } catch { self.error = error.localizedDescription }
            running = false; finished = true; selected.removeAll()
            scan()
        }
    }
    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    func loadPreview() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let examples: [(String, String, Int64, DeepCleanCore.Category, Scope)] = [
            ("Xcode DerivedData", "/Library/Developer/Xcode/DerivedData", 8_725_430_272, .safe, .global),
            ("node_modules", "/Documents/Projects/studio/node_modules", 1_842_655_232, .safe, .project),
            ("Next.js build cache", "/Documents/Projects/studio/.next", 645_922_816, .safe, .project),
            ("Xcode Archives", "/Library/Developer/Xcode/Archives", 3_221_225_472, .review, .global)
        ]
        let items = examples.map { title, suffix, size, category, scope in
            ScanItem(ruleID: title, title: title, tool: title.contains("Xcode") ? "xcode" : "node", path: home + suffix, scope: scope, category: category,
                     impact: String(localized: "Dữ liệu minh họa giao diện. Chạy quét để xem kết quả thật."), clean: .init(kind: .guide, command: String(localized: "Dữ liệu minh họa — không thể dọn.")), size: size, modifiedAt: Date())
        }
        history = [.init(items: items, skipped: [.init(path: "~/Library/CloudStorage", reason: "File Provider / iCloud")], visited: 2430)]
        latest = history.last
    }
}
