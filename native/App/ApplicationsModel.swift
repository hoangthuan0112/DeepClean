import SwiftUI
import AppKit
import DeepCleanCore

// Danh mục ứng dụng đã cài và việc gỡ chúng: phần chung của cả hai bản giao diện,
// nên không import framework giao diện nào.

@MainActor
final class ApplicationsModel: ObservableObject {
    @Published var applications: [InstalledApplication] = []
    @Published var skipped: [SkippedPath] = []
    @Published var selected: Set<String> = []
    @Published var loading = false
    @Published var preparing = false
    @Published var uninstalling = false
    @Published var error: String?
    @Published var plan: UninstallPlan?
    @Published var selectedArtifacts: Set<String> = []
    @Published var report: [String] = []
    @Published var finished = false
    @Published private(set) var bundleSizes: [String: Int64] = [:]
    @Published private(set) var unmeasured: Set<String> = []
    /// Lần mở gần nhất theo Spotlight (kMDItemLastUsedDate); thiếu khi Spotlight không ghi nhận.
    @Published private(set) var lastUsed: [String: Date] = [:]
    /// Đường dẫn bundle của các ứng dụng đang chạy.
    @Published private(set) var running: Set<String> = []
    private var sizingTask: Task<Void, Never>?
    private let iconCache = NSCache<NSString, NSImage>()
    private var loaded = false
    var chosen: [InstalledApplication] { applications.filter { selected.contains($0.id) && $0.removable } }
    private var ownPath: String { Bundle.main.bundleURL.path }
    private var ownID: String { Bundle.main.bundleIdentifier ?? "dev.deepclean.macos" }
    init(previewApplications: [InstalledApplication]? = nil, previewSizes: [String: Int64] = [:]) {
        if let previewApplications {
            applications = previewApplications; bundleSizes = previewSizes; loaded = true
            lastUsed = Dictionary(previewApplications.compactMap { app in Self.lastUsedDate(app.path).map { (app.id, $0) } },
                                  uniquingKeysWith: { a, _ in a })
        }
        updateRunning()
    }
    func updateRunning() {
        running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
    }
    func icon(for app: InstalledApplication) -> NSImage {
        if let image = iconCache.object(forKey: app.path as NSString) { return image }
        let image = NSWorkspace.shared.icon(forFile: app.path)
        iconCache.setObject(image, forKey: app.path as NSString)
        return image
    }

    func loadIfNeeded() { if !loaded { refresh() } }
    func refresh() {
        guard !loading, !uninstalling else { return }
        sizingTask?.cancel()
        bundleSizes = [:]; unmeasured = []; lastUsed = [:]
        updateRunning()
        loading = true; error = nil
        let ownPath = ownPath, ownID = ownID
        Task {
            defer { loading = false }
            do {
                let inventory = try await Task.detached(priority: .userInitiated) {
                    try ApplicationInventory.scan(ownBundleID: ownID, ownPath: ownPath)
                }.value
                applications = inventory.applications; skipped = inventory.skipped
                selected.formIntersection(Set(applications.map(\.id)))
                loaded = true
                measureBundles(inventory.applications)
            } catch { self.error = error.localizedDescription }
        }
    }
    private func measureBundles(_ apps: [InstalledApplication]) {
        // Đo ứng dụng gỡ được trước: đó là cột người dùng cần để quyết định.
        let ordered = apps.filter(\.removable) + apps.filter { !$0.removable }
        sizingTask = Task { [weak self] in
            // Ngày dùng gần nhất đọc từ Spotlight rất nhanh: lấy hết trước, rồi mới đo dung lượng.
            let paths = ordered.map(\.path)
            let dates = await Task.detached(priority: .utility) {
                Dictionary(paths.compactMap { path in Self.lastUsedDate(path).map { (path, $0) } }, uniquingKeysWith: { a, _ in a })
            }.value
            guard !Task.isCancelled else { return }
            self?.lastUsed = dates
            for app in ordered {
                guard !Task.isCancelled else { return }
                let size = await Task.detached(priority: .utility) {
                    ApplicationInventory.bundleBytes(at: app.path)
                }.value
                guard !Task.isCancelled else { return }
                if let size { self?.bundleSizes[app.id] = size }
                else { self?.unmeasured.insert(app.id) }
            }
        }
    }
    nonisolated static func lastUsedDate(_ path: String) -> Date? {
        guard let item = MDItemCreateWithURL(nil, URL(fileURLWithPath: path) as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
    func sizeLabel(for app: InstalledApplication) -> String {
        if let size = bundleSizes[app.id] { return bytes(size) }
        return unmeasured.contains(app.id) ? "Không đo được" : "Đang đo…"
    }
    func prepare(coordinator: AppModel) {
        guard !coordinator.busy, !preparing, !loading, !chosen.isEmpty else { return }
        preparing = true; coordinator.managingApplications = true; error = nil
        let apps = chosen, inventory = applications
        Task {
            defer { preparing = false; coordinator.managingApplications = false }
            do {
                let next = try await Task.detached(priority: .userInitiated) {
                    try UninstallPlan.prepare(applications: apps, allApplications: inventory)
                }.value
                selectedArtifacts = Set(next.artifacts.filter(\.selectedByDefault).map(\.id))
                report = []; finished = false; plan = next
            } catch { self.error = error.localizedDescription }
        }
    }
    func runningNames(for plan: UninstallPlan) -> [String] {
        runningApplications(for: plan).map { $0.localizedName ?? $0.bundleIdentifier ?? "Ứng dụng" }
    }
    private func runningApplications(for plan: UninstallPlan) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { running in
            plan.applications.contains { app in
                (app.bundleID != nil && running.bundleIdentifier == app.bundleID) || running.bundleURL.map { $0.path == app.path || $0.path.hasPrefix(app.path + "/") } == true
            }
        }
    }
    func requestQuit() {
        guard let plan, !uninstalling else { return }
        for app in runningApplications(for: plan) { _ = app.terminate() }
        error = "Đã yêu cầu đóng ứng dụng. Nếu có tài liệu chưa lưu, hãy xử lý trong ứng dụng đó rồi thử gỡ lại."
    }
    private func recycle(_ paths: [String]) async -> ([String: String], String?) {
        guard !paths.isEmpty else { return ([:], nil) }
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(paths.map { URL(fileURLWithPath: $0) }) { map, error in
                let result = Dictionary(map.map { ($0.key.path, $0.value.path) }, uniquingKeysWith: { a, _ in a })
                continuation.resume(returning: (result, error?.localizedDescription))
            }
        }
    }
    func execute(coordinator: AppModel) {
        guard let plan, !coordinator.busy, !uninstalling else { return }
        let running = runningNames(for: plan)
        guard running.isEmpty else { error = "Hãy đóng trước khi gỡ: " + running.joined(separator: ", "); return }
        uninstalling = true; coordinator.managingApplications = true; error = nil; report = []
        let selected = selectedArtifacts, ownID = ownID, ownPath = ownPath
        Task {
            defer { uninstalling = false; coordinator.managingApplications = false }
            var moved: [String: String] = [:]
            var targets: [UninstallArtifact] = []
            do {
                targets = try await Task.detached(priority: .userInitiated) {
                    let fresh = try ApplicationInventory.scan(ownBundleID: ownID, ownPath: ownPath)
                    return try plan.validatedTargets(selected: selected, currentApplications: fresh.applications)
                }.value
                // Recheck just before the first filesystem mutation, after the asynchronous preflight.
                guard runningNames(for: plan).isEmpty else { throw ApplicationError.invalidSelection }
                let appTargets = targets.filter { $0.kind == .application }
                let appResult = await recycle(appTargets.map(\.path))
                moved.merge(appResult.0, uniquingKeysWith: { a, _ in a })
                if let error = appResult.1 { report.append("Không chuyển được một số ứng dụng: " + error) }
                let fresh = try await Task.detached(priority: .userInitiated) {
                    try ApplicationInventory.scan(ownBundleID: ownID, ownPath: ownPath)
                }.value
                let remainingIDs = Set(fresh.applications.compactMap(\.bundleID))
                let owners = Set(plan.applications.filter { app in
                    guard moved[app.path] != nil else { return false }
                    return !plan.applications.contains { $0.bundleID == app.bundleID && moved[$0.path] == nil }
                }.map { $0.bundleID ?? $0.path })
                let dataTargets = targets.filter { $0.kind != .application && $0.owners.isSubset(of: owners) && $0.owners.isDisjoint(with: remainingIDs) }
                // Validate again after macOS has moved the app, before touching related data.
                try plan.validateArtifacts(dataTargets)
                var roots: [String] = []
                for target in dataTargets.sorted(by: { $0.path.count < $1.path.count }) {
                    if !roots.contains(where: { target.path.hasPrefix($0 + "/") }) { roots.append(target.path) }
                }
                let dataResult = await recycle(roots)
                moved.merge(dataResult.0, uniquingKeysWith: { a, _ in a })
                if let error = dataResult.1 { report.append("Không chuyển được một số dữ liệu: " + error) }
            } catch { self.error = error.localizedDescription; report.append(error.localizedDescription) }
            for target in targets {
                let success = moved[target.path] != nil || moved.keys.contains { target.path.hasPrefix($0 + "/") }
                report.append((success ? "✓ Đã chuyển vào Thùng rác: " : "– Giữ lại / không gỡ được: ") + target.path)
            }
            do {
                let directory = coordinator.storage.directory.appendingPathComponent("uninstalls")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let record: [String: Any] = ["date": ISO8601DateFormatter().string(from: Date()), "applications": plan.applications.map(\.path), "movedToTrash": moved, "log": report]
                try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("uninstall-\(plan.id.uuidString).json"), options: .atomic)
            } catch { self.error = "Không lưu được nhật ký: " + error.localizedDescription }
            finished = true
            applications.removeAll { moved[$0.path] != nil }
            self.selected.subtract(Set(moved.keys))
        }
    }
}

