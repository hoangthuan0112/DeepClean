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
    /// Lần gỡ vừa xong có chuyển hoặc xóa được mục nào không.
    @Published var changedAnything = false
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
        return unmeasured.contains(app.id) ? String(localized: "Không đo được") : String(localized: "Đang đo…")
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
    /// Tìm dữ liệu của những ứng dụng không còn cài trên máy. Kết quả dùng chung màn hình xem trước với việc gỡ.
    func findOrphans(coordinator: AppModel) {
        guard !coordinator.busy, !preparing, !loading, !uninstalling else { return }
        preparing = true; coordinator.managingApplications = true; error = nil
        let ownPath = ownPath, ownID = ownID
        Task {
            defer { preparing = false; coordinator.managingApplications = false }
            do {
                let next = try await Task.detached(priority: .userInitiated) {
                    // Luôn quét lại danh sách ứng dụng: một app vừa cài không được coi là đã gỡ.
                    let fresh = try ApplicationInventory.scan(ownBundleID: ownID, ownPath: ownPath)
                    return try UninstallPlan.orphans(allApplications: fresh.applications)
                }.value
                guard !next.artifacts.isEmpty else { error = String(localized: "Không tìm thấy phần sót lại nào của ứng dụng đã gỡ."); return }
                selectedArtifacts = Set(next.artifacts.filter(\.selectedByDefault).map(\.id))
                report = []; finished = false; plan = next
            } catch { self.error = error.localizedDescription }
        }
    }
    /// Số mục đang chọn sẽ bị xóa hẳn bằng quyền quản trị thay vì vào Thùng rác.
    func permanentCount(in plan: UninstallPlan) -> Int {
        plan.artifacts.filter { $0.needsAdmin && selectedArtifacts.contains($0.id) }.count
    }
    func runningNames(for plan: UninstallPlan) -> [String] {
        runningApplications(for: plan).map { $0.localizedName ?? $0.bundleIdentifier ?? String(localized: "Ứng dụng") }
    }
    private func runningApplications(for plan: UninstallPlan) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { running in
            plan.applications.contains { app in
                (app.bundleID != nil && running.bundleIdentifier == app.bundleID) || running.bundleURL.map { $0.path == app.path || $0.path.hasPrefix(app.path + "/") } == true
            }
        }
    }
    /// Đóng các app sắp gỡ: yêu cầu thoát trước, sau 2 giây còn chạy thì buộc đóng. Trả về tên app vẫn chưa đóng.
    private func quitRunning(for plan: UninstallPlan) async -> [String] {
        func wait(_ seconds: Double) async {
            let deadline = Date().addingTimeInterval(seconds)
            while !runningApplications(for: plan).isEmpty, Date() < deadline { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        guard !runningApplications(for: plan).isEmpty else { return [] }
        for app in runningApplications(for: plan) { _ = app.terminate() }
        await wait(2)
        for app in runningApplications(for: plan) { _ = app.forceTerminate() }
        await wait(5)
        return runningNames(for: plan)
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
        uninstalling = true; coordinator.managingApplications = true; error = nil; report = []
        let selected = selectedArtifacts, ownID = ownID, ownPath = ownPath
        Task {
            defer { uninstalling = false; coordinator.managingApplications = false }
            var moved: [String: String] = [:]
            var removed = Set<String>()
            var targets: [UninstallArtifact] = []
            let closing = runningNames(for: plan)
            let stuck = await quitRunning(for: plan)
            guard stuck.isEmpty else {
                error = String(localized: "Không đóng được: \(stuck.joined(separator: ", ")). Hãy đóng thủ công rồi thử lại.")
                return
            }
            if !closing.isEmpty { report.append(String(localized: "✓ Đã đóng: \(closing.joined(separator: ", "))")) }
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
                if let error = appResult.1 { report.append(String(localized: "Không chuyển được một số ứng dụng: \(error)")) }
                let fresh = try await Task.detached(priority: .userInitiated) {
                    try ApplicationInventory.scan(ownBundleID: ownID, ownPath: ownPath)
                }.value
                let remainingIDs = Set(fresh.applications.compactMap(\.bundleID))
                let owners = Set(plan.applications.filter { app in
                    guard moved[app.path] != nil else { return false }
                    return !plan.applications.contains { $0.bundleID == app.bundleID && moved[$0.path] == nil }
                }.map { $0.bundleID ?? $0.path })
                // Kế hoạch dọn phần sót lại không gỡ ứng dụng nào: mọi mục đã chọn đều là dữ liệu.
                let candidates = plan.applications.isEmpty ? targets
                    : targets.filter { $0.kind != .application && $0.owners.isSubset(of: owners) && $0.owners.isDisjoint(with: remainingIDs) }
                // Validate again after macOS has moved the app, before touching related data.
                // Mục vừa bị tạo lại (app lúc thoát ghi cache mới) thì bỏ qua, không dừng cả lần gỡ.
                let dataTargets = candidates.filter { (try? plan.validateArtifacts([$0])) != nil }
                let adminTargets = plan.adminTargets(dataTargets)
                var roots: [String] = []
                for target in dataTargets.filter({ !$0.needsAdmin }).sorted(by: { $0.path.count < $1.path.count }) {
                    if !roots.contains(where: { target.path.hasPrefix($0 + "/") }) { roots.append(target.path) }
                }
                // A loaded job keeps running after its plist is gone: stop it first.
                let labels = dataTargets.compactMap(plan.launchAgentLabel)
                if !labels.isEmpty {
                    await Task.detached(priority: .userInitiated) { labels.forEach(UninstallPlan.stopLaunchAgent) }.value
                    report.append(String(localized: "✓ Đã dừng tác vụ nền: \(labels.joined(separator: ", "))"))
                }
                let dataResult = await recycle(roots)
                moved.merge(dataResult.0, uniquingKeysWith: { a, _ in a })
                if let error = dataResult.1 { report.append(String(localized: "Không chuyển được một số dữ liệu: \(error)")) }
                // Phần cấp hệ thống: một script, một lần hỏi mật khẩu.
                if !adminTargets.isEmpty {
                    let script = try plan.adminScript(adminTargets)
                    if let result = await Task.detached(priority: .userInitiated, operation: { UninstallPlan.runAsAdmin(script) }).value {
                        for line in result.output.split(separator: "\n") {
                            if line.hasPrefix("OK ") { removed.insert(String(line.dropFirst(3))) }
                        }
                    } else {
                        report.append(String(localized: "– Chưa gỡ phần cấp hệ thống: bạn đã hủy hộp thoại mật khẩu hoặc lệnh không chạy được."))
                    }
                }
                // Permissions belong to the bundle ID: forget them once no copy of the app remains.
                let gone = owners.subtracting(remainingIDs).sorted()
                let reset = await Task.detached(priority: .userInitiated) { gone.filter(UninstallPlan.resetPrivacy) }.value
                if !reset.isEmpty { report.append(String(localized: "✓ Đã đặt lại quyền riêng tư của: \(reset.joined(separator: ", "))")) }
            } catch { self.error = error.localizedDescription; report.append(error.localizedDescription) }
            for target in targets {
                if removed.contains(target.path) { report.append(String(localized: "✓ Đã xóa (quyền quản trị): \(target.path)")); continue }
                let success = moved[target.path] != nil || moved.keys.contains { target.path.hasPrefix($0 + "/") }
                report.append(success ? String(localized: "✓ Đã chuyển vào Thùng rác: \(target.path)") : String(localized: "– Giữ lại / không gỡ được: \(target.path)"))
            }
            // Mục đã chọn nhưng bị bỏ qua vì thay đổi sau khi xem trước.
            let targeted = Set(targets.map(\.path))
            for artifact in plan.artifacts where selected.contains(artifact.id) && !targeted.contains(artifact.path)
                && UninstallPlan.itemExists(artifact.path) && !targets.isEmpty {
                report.append(String(localized: "– Giữ lại (đã thay đổi sau khi xem trước): \(artifact.path)"))
            }
            changedAnything = !moved.isEmpty || !removed.isEmpty
            do {
                let directory = coordinator.storage.directory.appendingPathComponent("uninstalls")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let record: [String: Any] = ["date": ISO8601DateFormatter().string(from: Date()), "applications": plan.applications.map(\.path), "movedToTrash": moved, "removedAsAdmin": removed.sorted(), "log": report]
                try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("uninstall-\(plan.id.uuidString).json"), options: .atomic)
            } catch { self.error = String(localized: "Không lưu được nhật ký: \(error.localizedDescription)") }
            finished = true
            applications.removeAll { moved[$0.path] != nil }
            self.selected.subtract(Set(moved.keys))
        }
    }
}

