import Foundation

public struct InstalledApplication: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let bundleID: String?
    public let version: String
    public let protectedReason: String?
    public var removable: Bool { protectedReason == nil }
}

public struct ApplicationInventory: Sendable {
    public let applications: [InstalledApplication]
    public let skipped: [SkippedPath]
    /// Allocated bundle bytes on disk. Nil means the measurement was incomplete.
    /// Run outside the main actor; this does not include data in the user's Library.
    public static func bundleBytes(at path: String) -> Int64? {
        guard path.hasSuffix(".app"), physicalPath(path) == path,
              FileManager.default.fileExists(atPath: path),
              let result = try? ProcessRunner.run("/usr/bin/du", ["-skx", path], timeout: 60),
              result.code == 0, !result.timedOut,
              let first = result.output.split(whereSeparator: \.isWhitespace).first,
              let kilobytes = Int64(first), kilobytes >= 0 else { return nil }
        let bytes = kilobytes.multipliedReportingOverflow(by: 1024)
        return bytes.overflow ? nil : bytes.partialValue
    }
    public static func defaultRoots(home: String) -> [String] {
        ["/Applications", home + "/Applications", "/System/Applications", "/System/Library/CoreServices/Applications", "/System/Cryptexes/App/System/Applications"]
    }
    public static func read(_ path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path + "/Contents/Info.plist")),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
        return object as? [String: Any]
    }
    public static func scan(roots: [String]? = nil, home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                            ownBundleID: String = "dev.deepclean.macos", ownPath: String? = nil) throws -> ApplicationInventory {
        let fm = FileManager.default
        var apps: [String: InstalledApplication] = [:]
        var skipped: [SkippedPath] = []
        let removableRoots = ["/Applications", home + "/Applications"]
        func walk(_ url: URL, depth: Int) throws {
            try Task.checkCancellation()
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true || values?.isSymbolicLink == true else { return }
            if url.pathExtension.lowercased() == "app" {
                let info = read(url.path)
                let bid = info?["CFBundleIdentifier"] as? String
                let name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
                let reason: String?
                if bid == ownBundleID || url.path == ownPath { reason = localized("Ứng dụng Deep Clean đang dùng") }
                else if url.path.hasPrefix("/System/") { reason = localized("Ứng dụng hệ thống macOS") }
                else if values?.isSymbolicLink == true || physicalPath(url.path) != url.path { reason = localized("Liên kết đến ứng dụng ở vị trí khác") }
                else if !removableRoots.contains(where: { url.path.hasPrefix($0 + "/") }) { reason = localized("Ngoài thư mục cài ứng dụng được hỗ trợ") }
                else if info == nil { reason = localized("Không xác thực được bundle ứng dụng") }
                else { reason = nil }
                apps[url.path] = InstalledApplication(path: url.path, name: name, bundleID: bid,
                    version: info?["CFBundleShortVersionString"] as? String ?? info?["CFBundleVersion"] as? String ?? "—", protectedReason: reason)
                return // Never list helpers or embedded apps as separate installed applications.
            }
            guard depth < 5, values?.isSymbolicLink != true, !url.lastPathComponent.hasPrefix("."), !url.pathExtension.lowercased().contains("bundle") else { return }
            do {
                for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                    try walk(child, depth: depth + 1)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { skipped.append(.init(path: url.path, reason: error.localizedDescription)) }
        }
        for root in roots ?? defaultRoots(home: home) where fm.fileExists(atPath: root) {
            try walk(URL(fileURLWithPath: root), depth: 0)
        }
        return ApplicationInventory(applications: apps.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, skipped: skipped)
    }
}

public struct UninstallArtifact: Identifiable, Sendable {
    public enum Kind: String, Sendable { case application, exactData, reviewData, sharedData }
    public var id: String { path }
    public let path: String
    public let title: String
    public let kind: Kind
    public let owners: Set<String>
    public let size: Int64?
    public let note: String
    public let fileNumber: UInt64
    public let deviceNumber: UInt64
    /// Outside the home, in one of the system folders the plan allows.
    public var system: Bool = false
    /// The current user cannot remove it: goes into the administrator script.
    public var needsAdmin: Bool = false
    public var selectable: Bool { kind != .sharedData }
    public var selectedByDefault: Bool { kind == .application || kind == .exactData }
}

public struct UninstallPlan: Identifiable, Sendable {
    public let id = UUID()
    public let applications: [InstalledApplication]
    public let artifacts: [UninstallArtifact]
    public let skipped: [SkippedPath]
    public let home: String
    public let keptBundleIDs: Set<String>
    /// Per-user system folders outside the home (cache, temp and code-sign clones under
    /// /var/folders) whose direct children may be removed when named after the app.
    public let userRoots: [String]
    /// Prefix of the system folders: empty on a real Mac, a scratch folder in tests.
    public let systemRoot: String
    public func estimatedBytes(selected: Set<String>) -> Int64 {
        var roots: [String] = []
        var total: Int64 = 0
        for artifact in artifacts.filter({ selected.contains($0.id) }).sorted(by: { $0.path.count < $1.path.count }) {
            if roots.contains(where: { artifact.path == $0 || artifact.path.hasPrefix($0 + "/") }) { continue }
            roots.append(artifact.path); total += artifact.size ?? 0
        }
        return total
    }
    /// Revalidate every selected path before any application is moved to Trash.
    public func validatedTargets(selected: Set<String>, currentApplications: [InstalledApplication]) throws -> [UninstallArtifact] {
        let known = Set(artifacts.filter(\.selectable).map(\.id))
        guard selected.isSubset(of: known), applications.allSatisfy({ selected.contains($0.path) }) else {
            throw ApplicationError.invalidSelection
        }
        let selectedAppPaths = Set(applications.map(\.path))
        let currentByPath = Dictionary(currentApplications.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for app in applications {
            guard let current = currentByPath[app.path], current.removable, current.bundleID == app.bundleID else {
                throw ApplicationError.changedPath(app.path)
            }
        }
        let otherIDs = Set(currentApplications.filter { !selectedAppPaths.contains($0.path) }.compactMap(\.bundleID))
        var targets: [UninstallArtifact] = []
        for artifact in artifacts where selected.contains(artifact.id) {
            guard artifact.kind != .sharedData else { throw ApplicationError.invalidSelection }
            if artifact.kind != .application, !artifact.owners.isDisjoint(with: otherIDs) {
                throw ApplicationError.sharedData(artifact.path)
            }
            guard Self.itemExists(artifact.path) else { continue }
            try Self.validatePath(artifact.path, kind: artifact.kind, home: home, userRoots: userRoots, systemRoot: artifact.system ? systemRoot : nil)
            if try !unchanged(artifact) {
                // The app itself must be the very bundle that was reviewed; data that was recreated since is left alone.
                if artifact.kind == .application { throw ApplicationError.changedPath(artifact.path) }
                continue
            }
            targets.append(artifact)
        }
        return targets
    }
    public func validateArtifacts(_ artifacts: [UninstallArtifact]) throws {
        let known = Set(self.artifacts.map(\.id))
        for artifact in artifacts {
            guard known.contains(artifact.id), artifact.selectable else { throw ApplicationError.invalidSelection }
            try Self.validatePath(artifact.path, kind: artifact.kind, home: home, userRoots: userRoots, systemRoot: artifact.system ? systemRoot : nil)
            guard try unchanged(artifact) else { throw ApplicationError.changedPath(artifact.path) }
        }
    }
    /// Still the item that was reviewed. A plain file in the user's Library may have been rewritten in place:
    /// preferences are saved by replacing the file, which gives it a new inode. Its path has just been
    /// validated (in scope, no symlink), so the rewritten file is the same thing to remove.
    func unchanged(_ artifact: UninstallArtifact) throws -> Bool {
        let current = try Self.identity(artifact.path)
        if current.0 == artifact.fileNumber, current.1 == artifact.deviceNumber { return true }
        guard artifact.kind != .application, !artifact.system, current.1 == artifact.deviceNumber else { return false }
        let type = try FileManager.default.attributesOfItem(atPath: artifact.path)[.type] as? FileAttributeType
        return type == .typeRegular
    }
    static func identity(_ path: String) throws -> (UInt64, UInt64) {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard let inode = attrs[.systemFileNumber] as? NSNumber, let device = attrs[.systemNumber] as? NSNumber else { throw ApplicationError.changedPath(path) }
        return (inode.uint64Value, device.uint64Value)
    }
    /// Exists without following a final symlink, so a dangling link still counts.
    public static func itemExists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    }
    static func isSymlink(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
    /// Hidden folders in the home that are never offered, whatever the app is called.
    static let protectedDotNames: Set<String> = ["trash", "ssh", "gnupg", "config", "local", "cache", "aws", "kube", "docker", "npm", "git", "zsh_sessions"]
    static func validatePath(_ path: String, kind: UninstallArtifact.Kind, home: String, userRoots: [String] = [], systemRoot: String? = nil) throws {
        guard path.hasPrefix("/"), !path.contains("\n"), !path.contains("\r") else { throw ApplicationError.changedPath(path) }
        if let systemRoot {
            // A direct child of an allowed system folder. In /usr/local/bin only a link, removed as a link.
            let parent = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
            guard kind == .exactData || kind == .reviewData, systemParents(systemRoot).contains(parent), physicalPath(parent) == parent,
                  !name.isEmpty, !name.hasPrefix(".") else { throw ApplicationError.changedPath(path) }
            if parent == systemRoot + "/usr/local/bin" { guard isSymlink(path) else { throw ApplicationError.changedPath(path) } }
            else { guard physicalPath(path) == path else { throw ApplicationError.changedPath(path) } }
            return
        }
        // Internet Plug-Ins often holds links into the app's own data; only the link itself is
        // moved to Trash, so the final component may be a link there and nowhere else.
        let parent = (path as NSString).deletingLastPathComponent
        if kind != .application, parent == home + "/Library/Internet Plug-Ins", isSymlink(path) {
            guard physicalPath(parent) == parent else { throw ApplicationError.changedPath(path) }
        } else {
            guard physicalPath(path) == path else { throw ApplicationError.changedPath(path) }
        }
        if kind == .application {
            let allowed = ["/Applications", home + "/Applications"]
            guard path.hasSuffix(".app"), allowed.contains(where: { path.hasPrefix($0 + "/") }) else { throw ApplicationError.changedPath(path) }
        } else {
            guard kind != .sharedData, !path.contains("/Keychains/") else { throw ApplicationError.changedPath(path) }
            let name = (path as NSString).lastPathComponent
            if userRoots.contains(parent) {
                // A direct child of the user's own cache/temp folder, named after a bundle ID.
                guard validBundleID(name) else { throw ApplicationError.changedPath(path) }
            } else if parent == home || parent == home + "/.config" {
                // A tool folder such as ~/.editor or ~/.config/editor.
                let bare = parent == home ? String(name.dropFirst()) : name
                guard parent != home || name.hasPrefix("."), validDotName(bare) else { throw ApplicationError.changedPath(path) }
            } else {
                guard path.hasPrefix(home + "/Library/") else { throw ApplicationError.changedPath(path) }
                // Group containers only as a whole, never something inside one.
                if path.contains("/Group Containers/") {
                    guard parent == home + "/Library/Group Containers", validGroupID(name) else { throw ApplicationError.changedPath(path) }
                }
            }
        }
    }
    /// `temporaryDirectory` locates the per-user system folders; `groups` returns the app groups a
    /// bundle declares in its code signature. Both are parameters so tests need no signed app.
    public static func prepare(applications: [InstalledApplication], allApplications: [InstalledApplication], home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                               temporaryDirectory: String = NSTemporaryDirectory(),
                               groups: (String) -> [String] = UninstallPlan.applicationGroups,
                               catalog: CaskCatalog = .shared, systemRoot: String = "") throws -> UninstallPlan {
        guard !applications.isEmpty, applications.allSatisfy(\.removable) else { throw ApplicationError.protectedApplication }
        let home = physicalPath(home), fm = FileManager.default
        let selectedPaths = Set(applications.map(\.path))
        let kept = Set(allApplications.filter { !selectedPaths.contains($0.path) }.compactMap(\.bundleID))
        var artifacts: [String: UninstallArtifact] = [:]
        var skipped: [SkippedPath] = []
        let userRoots = Self.userRoots(temporaryDirectory)
        func add(_ path: String, title: String, kind: UninstallArtifact.Kind, owner: String, note: String, system: Bool = false) throws {
            try Task.checkCancellation()
            guard itemExists(path) else { return }
            do {
                if kind != .sharedData { try validatePath(path, kind: kind, home: home, userRoots: userRoots, systemRoot: system ? systemRoot : nil) }
                let identity = try identity(path)
                var owners = artifacts[path]?.owners ?? []
                owners.insert(owner)
                let result = try ProcessRunner.run("/usr/bin/du", ["-skx", path], timeout: 60)
                let size = result.code == 0 ? result.output.split(whereSeparator: \.isWhitespace).first.flatMap { Int64($0) }.map { $0 * 1024 } : nil
                let needsAdmin = system && !fm.isWritableFile(atPath: (path as NSString).deletingLastPathComponent)
                artifacts[path] = .init(path: path, title: title, kind: kind, owners: owners, size: size,
                                        note: note + (needsAdmin ? localized(" Cần mật khẩu quản trị; sẽ bị xóa hẳn, không vào Thùng rác.") : ""),
                                        fileNumber: identity.0, deviceNumber: identity.1, system: system, needsAdmin: needsAdmin)
            } catch { skipped.append(.init(path: path, reason: error.localizedDescription)) }
        }
        let knownSupport: [String: String] = [
            "com.google.Chrome": "Google/Chrome", "com.microsoft.edgemac": "Microsoft Edge", "org.mozilla.firefox": "Firefox",
            "com.microsoft.VSCode": "Code", "com.todesktop.230313mzl4w4u92": "Cursor", "com.hnc.Discord": "discord",
            "com.tinyspeck.slackmacgap": "Slack", "com.spotify.client": "Spotify", "com.postmanlabs.mac": "Postman"
        ]
        let keptNames = Set(allApplications.filter { !selectedPaths.contains($0.path) }
            .flatMap { [$0.name, URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent] })
        let keptDotNames = Set(keptNames.flatMap(Self.dotNames))
        /// Catalog patterns of the apps that stay: an item two apps list is shared.
        let keptPatterns = Set(allApplications.filter { !selectedPaths.contains($0.path) }.flatMap { other -> [String] in
            guard let id = other.bundleID else { return [] }
            return catalog.entry(appFile: (other.path as NSString).lastPathComponent, bundleID: id)?.p ?? []
        })
        /// App groups declared by the apps that stay installed, read once and only when needed.
        var keptGroupsCache: Set<String>?
        func keptGroups() -> Set<String> {
            if let keptGroupsCache { return keptGroupsCache }
            let found = Set(allApplications.filter { !selectedPaths.contains($0.path) && !$0.path.hasPrefix("/System/") }.flatMap { groups($0.path) })
            keptGroupsCache = found
            return found
        }
        /// An identifier owned by a kept app: equal to its bundle ID or nested under it.
        func ownedByKept(_ id: String) -> Bool { kept.contains { id == $0 || id.hasPrefix($0 + ".") } }
        /// Data the app leaves outside its exact bundle ID: helpers and extensions it ships
        /// (their own bundle IDs), identifiers nested under its bundle ID, crash reports and
        /// plug-in links into its data.
        func addLeftovers(of app: InstalledApplication, bid: String, data: [(String, String)], names: Set<String>) throws {
            let library = home + "/Library/"
            let embedded = embeddedBundles(in: app.path)
            // Only helpers in the app's own vendor namespace: shared frameworks such as
            // Sparkle ship the same XPC bundle ID inside many apps.
            let vendor = bid.split(separator: ".").prefix(2).joined(separator: ".") + "."
            let helperIDs = Set(embedded.compactMap(\.id)).filter { $0 != bid && $0.hasPrefix(vendor) && validBundleID($0) && !ownedByKept($0) }
            for id in helperIDs.sorted() {
                let note = localized("Khớp chính xác bundle ID \(id) của thành phần đi kèm \(app.name).")
                for (relative, title) in data {
                    try add(library + relative.replacingOccurrences(of: bid, with: id), title: localized("\(title) (thành phần đi kèm)"), kind: .exactData, owner: bid, note: note)
                }
            }
            // Identifiers nested under an owned bundle ID (extensions, helpers, widgets).
            let owned = [bid] + helperIDs.sorted()
            let suffixes = [".plist.lockfile", ".plist", ".savedState", ".binarycookies"]
            for folder in ["Preferences", "Containers", "Application Scripts", "Caches", "Application Support", "Logs",
                           "HTTPStorages", "WebKit", "Saved Application State"] {
                for entry in (try? fm.contentsOfDirectory(atPath: library + folder)) ?? [] {
                    var id = entry
                    if let suffix = suffixes.first(where: { entry.hasSuffix($0) }) { id = String(entry.dropLast(suffix.count)) }
                    guard let parent = owned.first(where: { id.hasPrefix($0 + ".") }), validBundleID(id), !ownedByKept(id) else { continue }
                    let path = library + folder + "/" + entry
                    if artifacts[path] == nil {
                        try add(path, title: folder, kind: .exactData, owner: bid, note: localized("Nằm trong bundle ID \(parent) của \(app.name)."))
                    }
                }
            }
            // The user's cache, temp and code-sign-clone folders under /var/folders.
            for root in userRoots {
                for entry in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
                    guard owned.contains(where: { entry == $0 || entry.hasPrefix($0 + ".") }), validBundleID(entry), !ownedByKept(entry) else { continue }
                    try add(root + "/" + entry, title: localized("Cache và tệp tạm của hệ thống"), kind: .exactData, owner: bid,
                            note: localized("Thư mục tạm macOS tạo riêng cho \(entry). Sẽ được tạo lại nếu cài lại ứng dụng."))
                }
            }
            // Background jobs that launchd starts: the user's own, then the system-wide ones.
            let supportRoots = names.map { library + "Application Support/" + $0 + "/" }
            let entry = catalog.entry(appFile: (app.path as NSString).lastPathComponent, bundleID: bid)
            let knownLabels = Set(entry?.l ?? [])
            var helperTools = Set<String>()
            for (folder, system) in [(library + "LaunchAgents", false), (systemRoot + "/Library/LaunchAgents", true), (systemRoot + "/Library/LaunchDaemons", true)] {
                for file in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
                    let path = folder + "/" + file
                    guard let job = job(path) else { continue }
                    let label = job.label, programs = job.programs
                    let byID = !ownedByKept(label) && (owned.contains { label == $0 || label.hasPrefix($0 + ".") } || knownLabels.contains(label) || job.associated.contains(where: owned.contains))
                    let intoApp = programs.contains { $0.hasPrefix(app.path + "/") }
                    let intoSupport = programs.contains { program in supportRoots.contains { program.hasPrefix($0) } }
                    guard byID || intoApp || intoSupport else { continue }
                    let tools = programs.filter { ($0 as NSString).deletingLastPathComponent == systemRoot + "/Library/PrivilegedHelperTools" }
                    // Certain when the job runs the app itself, or carries its ID and runs nothing else that still exists.
                    let certain = intoApp || (byID && programs.allSatisfy { $0.hasPrefix(app.path + "/") || !itemExists($0) || tools.contains($0) })
                    if certain { helperTools.formUnion(tools) }
                    try add(path, title: system ? localized("Tác vụ nền cấp hệ thống") : localized("Tác vụ nền khi đăng nhập"), kind: certain ? .exactData : .reviewData, owner: bid,
                            note: (programs.first.map { localized("Tác vụ \(label) chạy \($0). Sẽ được dừng trước khi gỡ.") } ?? localized("Tác vụ \(label). Sẽ được dừng trước khi gỡ."))
                                  + (certain ? "" : localized(" Chỉ khớp qua tên hoặc thư mục dữ liệu; hãy kiểm tra trước khi chọn.")), system: system)
                }
            }
            // Privileged helpers: named after an owned ID, or run by one of the app's own jobs.
            let helpers = systemRoot + "/Library/PrivilegedHelperTools"
            for tool in (try? fm.contentsOfDirectory(atPath: helpers)) ?? [] {
                let named = owned.contains { tool == $0 || tool.hasPrefix($0 + ".") } && !ownedByKept(tool)
                guard named || helperTools.contains(helpers + "/" + tool) else { continue }
                try add(helpers + "/" + tool, title: localized("Công cụ trợ giúp đặc quyền"), kind: .exactData, owner: bid, note: localized("Chạy với quyền root thay cho \(app.name)."), system: true)
            }
            // System-wide data under the exact bundle ID.
            for id in owned {
                for (folder, suffix) in [("Application Support", ""), ("Caches", ""), ("Logs", ""), ("Preferences", ".plist")] {
                    try add(systemRoot + "/Library/" + folder + "/" + id + suffix, title: localized("\(folder) (toàn máy)"), kind: .exactData, owner: bid,
                            note: localized("Khớp chính xác bundle ID \(id), dùng chung cho mọi tài khoản trên máy."), system: true)
                }
            }
            // Command-line links that point into the app.
            let bin = systemRoot + "/usr/local/bin"
            for link in (try? fm.contentsOfDirectory(atPath: bin)) ?? [] where isSymlink(bin + "/" + link) {
                guard let target = try? fm.destinationOfSymbolicLink(atPath: bin + "/" + link), target.hasPrefix(app.path + "/") else { continue }
                try add(bin + "/" + link, title: localized("Lệnh dòng lệnh"), kind: .exactData, owner: bid, note: localized("Liên kết tới \(target)."), system: true)
            }
            // Installer receipts: the app's own package IDs and those the catalog records.
            let receipts = systemRoot + "/private/var/db/receipts"
            let packages = entry?.k ?? []
            for file in (try? fm.contentsOfDirectory(atPath: receipts)) ?? [] where file.hasSuffix(".plist") {
                let id = String(file.dropLast(6))
                guard validBundleID(id), !ownedByKept(id),
                      owned.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) || packages.contains(where: { fnmatch($0, id, 0) == 0 }) else { continue }
                try add(receipts + "/" + file, title: localized("Biên nhận gói cài"), kind: .exactData, owner: bid, note: localized("macOS ghi nhận gói \(id) đã cài. Sẽ được xóa bằng pkgutil --forget."), system: true)
            }
            // What Homebrew Cask records this app as leaving behind.
            for pattern in entry?.p ?? [] {
                let system = !pattern.hasPrefix("~/")
                for path in expand(pattern, home: home, systemRoot: systemRoot) where artifacts[path] == nil {
                    let name = (path as NSString).lastPathComponent, parent = (path as NSString).deletingLastPathComponent
                    if !system, parent == home + "/Library", standardLibraryFolders.contains(name) { continue }
                    guard (try? validatePath(path, kind: .reviewData, home: home, userRoots: userRoots, systemRoot: system ? systemRoot : nil)) != nil else { continue }
                    let id = identifier(of: name).lowercased()
                    let exact = owned.contains { id == $0.lowercased() || id.hasPrefix($0.lowercased() + ".") } && !kept.contains { id == $0.lowercased() || id.hasPrefix($0.lowercased() + ".") }
                    let shared = keptPatterns.contains(pattern)
                    try add(path, title: localized("Theo danh mục Homebrew Cask"), kind: shared ? .sharedData : exact ? .exactData : .reviewData, owner: bid,
                            note: shared ? localized("Danh mục ghi nhận ứng dụng khác đang cài cũng dùng mục này; giữ nguyên.")
                                         : exact ? localized("Mang bundle ID của \(app.name) và có trong danh mục Homebrew Cask.")
                                                 : localized("Homebrew Cask ghi nhận \(app.name) để lại mục này. Có thể chứa tài khoản, hồ sơ hoặc dữ liệu cá nhân; mặc định không chọn."),
                            system: system)
                }
            }
            // Crash reports, named after the executable of the app or of a helper it ships.
            let executables = Set(([ApplicationInventory.read(app.path)?["CFBundleExecutable"] as? String] + embedded.map(\.executable)).compactMap { $0 })
                .filter { !$0.isEmpty && !$0.contains("/") && !$0.hasPrefix(".") && !keptNames.contains($0) }
            let crashNote = localized("Báo cáo sự cố của \(app.name). Không chứa dữ liệu cá nhân của bạn.")
            let crashReporter = library + "Application Support/CrashReporter"
            for file in (try? fm.contentsOfDirectory(atPath: crashReporter)) ?? [] where file.hasSuffix(".plist") {
                guard let exe = executables.first(where: { file.hasPrefix($0 + "_") }) else { continue }
                if UUID(uuidString: String(file.dropFirst(exe.count + 1).dropLast(6))) != nil {
                    try add(crashReporter + "/" + file, title: localized("Báo cáo sự cố"), kind: .exactData, owner: bid, note: crashNote)
                }
            }
            let diagnostics = library + "Logs/DiagnosticReports"
            for file in (try? fm.contentsOfDirectory(atPath: diagnostics)) ?? []
            where [".ips", ".crash", ".hang", ".spin", ".diag"].contains(where: { file.hasSuffix($0) }) {
                // "<Executable>-2026-01-02-030405.ips" or "<Executable>_2026-01-02-030405_host.crash"
                guard executables.contains(where: { exe in
                    (file.hasPrefix(exe + "-") || file.hasPrefix(exe + "_")) && file.dropFirst(exe.count + 1).first?.isNumber == true
                }) else { continue }
                try add(diagnostics + "/" + file, title: localized("Báo cáo sự cố"), kind: .exactData, owner: bid, note: crashNote)
            }
            // Browser plug-ins: a bundle under the app's ID, or a link into the app or its data.
            let plugIns = library + "Internet Plug-Ins"
            for entry in (try? fm.contentsOfDirectory(atPath: plugIns)) ?? [] {
                let path = plugIns + "/" + entry
                if isSymlink(path) {
                    guard let target = try? fm.destinationOfSymbolicLink(atPath: path), target.hasPrefix("/") else { continue }
                    let intoApp = target.hasPrefix(app.path + "/"), intoSupport = supportRoots.contains { target.hasPrefix($0) }
                    guard intoApp || intoSupport else { continue }
                    // A dangling link is junk; a live link into name-matched data needs review.
                    let kind: UninstallArtifact.Kind = intoApp || !itemExists(target) ? .exactData : .reviewData
                    try add(path, title: localized("Plug-in trình duyệt"), kind: kind, owner: bid, note: localized("Liên kết tới \(target)."))
                } else if let id = ApplicationInventory.read(path)?["CFBundleIdentifier"] as? String, id == bid || owned.contains(where: { id.hasPrefix($0 + ".") }), !ownedByKept(id) {
                    try add(path, title: localized("Plug-in trình duyệt"), kind: .exactData, owner: bid, note: localized("Plug-in có bundle ID \(id) của \(app.name)."))
                }
            }
        }
        for app in applications {
            try add(app.path, title: app.name, kind: .application, owner: app.bundleID ?? app.path, note: localized("Bundle ứng dụng"))
            guard let bid = app.bundleID, validBundleID(bid) else { continue }
            let note = localized("Khớp chính xác bundle ID \(bid). Có thể chứa tài khoản, cấu hình hoặc dữ liệu cá nhân.")
            let data: [(String, String)] = [
                ("Caches/\(bid)", "Cache"), ("Application Support/\(bid)", localized("Dữ liệu hỗ trợ")),
                ("Preferences/\(bid).plist", localized("Cài đặt")), ("Preferences/\(bid).plist.lockfile", localized("Khóa cài đặt")),
                ("Logs/\(bid)", "Logs"), ("Saved Application State/\(bid).savedState", localized("Trạng thái cửa sổ")),
                ("HTTPStorages/\(bid)", "HTTP storage"), ("HTTPStorages/\(bid).binarycookies", "Cookies"),
                ("WebKit/\(bid)", "WebKit"), ("Containers/\(bid)", localized("Dữ liệu sandbox")),
                ("Application Scripts/\(bid)", localized("Script ứng dụng"))
            ]
            if kept.contains(bid) {
                skipped.append(.init(path: app.path, reason: localized("Giữ dữ liệu liên quan vì còn bản cài khác dùng bundle ID \(bid).")))
                continue
            }
            for (relative, title) in data { try add(home + "/Library/" + relative, title: title, kind: .exactData, owner: bid, note: note) }
            let basename = URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent
            let names = Set([app.name, basename].filter { !$0.isEmpty && !$0.contains("/") && !$0.contains("\n") && !$0.hasPrefix(".") })
            for name in names {
                for base in ["Application Support", "Caches", "Logs"] {
                    let path = home + "/Library/" + base + "/" + name
                    if artifacts[path] == nil { try add(path, title: base, kind: .reviewData, owner: bid, note: localized("Chỉ khớp tên ứng dụng; có thể dùng chung. Mặc định không chọn.")) }
                }
            }
            if let support = knownSupport[bid] {
                let path = home + "/Library/Application Support/" + support
                if artifacts[path] == nil { try add(path, title: localized("Hồ sơ và dữ liệu ứng dụng"), kind: .reviewData, owner: bid, note: localized("Hồ sơ của \(app.name), có thể chứa dữ liệu cá nhân. Chỉ chọn khi bạn muốn xóa cả hồ sơ.")) }
            }
            // Tool folders in the home named after the app (~/.editor, ~/.config/editor).
            for name in Set(names.flatMap(Self.dotNames)).subtracting(keptDotNames).sorted() {
                for path in [home + "/." + name, home + "/.config/" + name] where artifacts[path] == nil {
                    try add(path, title: localized("Thư mục ẩn trong thư mục nhà"), kind: .reviewData, owner: bid,
                            note: localized("Chỉ khớp tên ứng dụng. Có thể thuộc một công cụ dòng lệnh cùng tên và chứa lịch sử, cấu hình. Mặc định không chọn."))
                }
            }
            // Group containers the app declares in its own code signature.
            let groupRoot = home + "/Library/Group Containers/"
            for group in Set(groups(app.path)).filter({ validGroupID($0) && itemExists(groupRoot + $0) }).sorted() {
                let shared = keptGroups().contains(group) || kept.contains { group.contains($0) }
                try add(groupRoot + group, title: localized("Dữ liệu nhóm ứng dụng"), kind: shared ? .sharedData : .exactData, owner: bid,
                        note: shared ? localized("Nhóm \(group) còn được ứng dụng khác đang cài dùng chung; giữ nguyên.")
                                     : localized("\(app.name) khai báo nhóm \(group) trong chữ ký; không còn ứng dụng nào khác dùng nhóm này. Có thể chứa tài khoản, tài liệu hoặc dữ liệu cá nhân của ứng dụng."))
            }
            try addLeftovers(of: app, bid: bid, data: data, names: names)
            // ByHost preferences have an exact bundle-ID prefix followed by the host UUID.
            let byHost = home + "/Library/Preferences/ByHost"
            for file in (try? fm.contentsOfDirectory(atPath: byHost)) ?? [] where file.hasPrefix(bid + ".") && file.hasSuffix(".plist") {
                let suffix = String(file.dropFirst(bid.count + 1).dropLast(6))
                if UUID(uuidString: suffix) != nil { try add(byHost + "/" + file, title: localized("Cài đặt theo máy"), kind: .exactData, owner: bid, note: note) }
            }
        }
        guard applications.allSatisfy({ artifacts[$0.path] != nil }) else { throw ApplicationError.invalidSelection }
        return .init(applications: applications, artifacts: artifacts.values.sorted {
            if $0.kind == .application && $1.kind != .application { return true }
            if $1.kind == .application && $0.kind != .application { return false }
            return $0.path < $1.path
        }, skipped: skipped, home: home, keptBundleIDs: kept, userRoots: userRoots, systemRoot: systemRoot)
    }
    static func propertyList(_ path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
    /// The user's own cache (C), temp (T) and code-sign clone (X) folders, siblings under /var/folders.
    static func userRoots(_ temporaryDirectory: String) -> [String] {
        let temp = userTemporaryDirectory(temporaryDirectory)
        guard (temp as NSString).lastPathComponent == "T" else { return [temp] }
        let base = (temp as NSString).deletingLastPathComponent
        return ["C", "T", "X"].map { base + "/" + $0 }.filter { physicalPath($0) == $0 && itemExists($0) }
    }
    /// Folder names a tool of that name would use in the home: "Editor Pro" → editorpro, editor-pro.
    static func dotNames(_ name: String) -> [String] {
        let lower = name.lowercased()
        return Set([lower.replacingOccurrences(of: " ", with: ""), lower.replacingOccurrences(of: " ", with: "-")]).filter(validDotName)
    }
    static func validDotName(_ name: String) -> Bool {
        name.count >= 2 && !protectedDotNames.contains(name.lowercased()) && name.first?.isLetter == true
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
    static func validGroupID(_ id: String) -> Bool {
        id.count >= 3 && !id.hasPrefix(".") && id.contains(".")
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }
    /// App groups in the bundle's code signature (`com.apple.security.application-groups`).
    public static func applicationGroups(_ appPath: String) -> [String] {
        guard let result = try? ProcessRunner.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", appPath], timeout: 15),
              let start = result.output.range(of: "<?xml"), let end = result.output.range(of: "</plist>", range: start.lowerBound..<result.output.endIndex),
              let data = String(result.output[start.lowerBound..<end.upperBound]).data(using: .utf8),
              let entitlements = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
    /// The launchd label of a selected job in the user's LaunchAgents, to stop it before removal.
    public func launchAgentLabel(_ artifact: UninstallArtifact) -> String? {
        guard (artifact.path as NSString).deletingLastPathComponent == home + "/Library/LaunchAgents", let label = Self.job(artifact.path)?.label else { return nil }
        return label.isEmpty || label.contains("/") || label.contains("\n") ? nil : label
    }
    /// Stops a job of the current user; a job that is not loaded is not an error.
    public static func stopLaunchAgent(label: String) {
        _ = try? ProcessRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())/" + label], timeout: 15)
    }
    /// Forgets the privacy permissions (camera, files, accessibility…) granted to a removed app.
    public static func resetPrivacy(bundleID: String) -> Bool {
        guard validBundleID(bundleID), let result = try? ProcessRunner.run("/usr/bin/tccutil", ["reset", "All", bundleID], timeout: 15) else { return false }
        return result.code == 0 && !result.timedOut
    }
    /// Bundles an app ships inside itself (login items, helpers, extensions, XPC services).
    static func embeddedBundles(in appPath: String, limit: Int = 64) -> [(id: String?, executable: String?)] {
        let contents = URL(fileURLWithPath: appPath + "/Contents")
        guard let walker = FileManager.default.enumerator(at: contents, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var found: [(String?, String?)] = []
        for case let url as URL in walker {
            if walker.level > 6 { walker.skipDescendants(); continue }
            guard ["app", "appex", "xpc"].contains(url.pathExtension.lowercased()),
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            let info = ApplicationInventory.read(url.path)
            found.append((info?["CFBundleIdentifier"] as? String, info?["CFBundleExecutable"] as? String))
            if found.count >= limit { break }
        }
        return found
    }
    static func validBundleID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
    }
}

public enum ApplicationError: LocalizedError {
    case protectedApplication, invalidSelection, changedPath(String), sharedData(String)
    public var errorDescription: String? {
        switch self {
        case .protectedApplication: return localized("Không thể gỡ ứng dụng hệ thống hoặc Deep Clean đang dùng.")
        case .invalidSelection: return localized("Lựa chọn gỡ không hợp lệ. Hãy rà lại dữ liệu liên quan.")
        case .changedPath(let path): return localized("Đường dẫn đã thay đổi, là symlink hoặc ngoài phạm vi được phép: \(path)")
        case .sharedData(let path): return localized("Còn ứng dụng dùng chung dữ liệu này, đã từ chối gỡ: \(path)")
        }
    }
}
