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
                if bid == ownBundleID || url.path == ownPath { reason = "Ứng dụng Deep Clean đang dùng" }
                else if url.path.hasPrefix("/System/") { reason = "Ứng dụng hệ thống macOS" }
                else if values?.isSymbolicLink == true || physicalPath(url.path) != url.path { reason = "Liên kết đến ứng dụng ở vị trí khác" }
                else if !removableRoots.contains(where: { url.path.hasPrefix($0 + "/") }) { reason = "Ngoài thư mục cài ứng dụng được hỗ trợ" }
                else if info == nil { reason = "Không xác thực được bundle ứng dụng" }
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
            try Self.validatePath(artifact.path, kind: artifact.kind, home: home)
            let identity = try Self.identity(artifact.path)
            guard identity.0 == artifact.fileNumber, identity.1 == artifact.deviceNumber else { throw ApplicationError.changedPath(artifact.path) }
            targets.append(artifact)
        }
        return targets
    }
    public func validateArtifacts(_ artifacts: [UninstallArtifact]) throws {
        let known = Set(self.artifacts.map(\.id))
        for artifact in artifacts {
            guard known.contains(artifact.id), artifact.selectable else { throw ApplicationError.invalidSelection }
            try Self.validatePath(artifact.path, kind: artifact.kind, home: home)
            let current = try Self.identity(artifact.path)
            guard current.0 == artifact.fileNumber, current.1 == artifact.deviceNumber else { throw ApplicationError.changedPath(artifact.path) }
        }
    }
    static func identity(_ path: String) throws -> (UInt64, UInt64) {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard let inode = attrs[.systemFileNumber] as? NSNumber, let device = attrs[.systemNumber] as? NSNumber else { throw ApplicationError.changedPath(path) }
        return (inode.uint64Value, device.uint64Value)
    }
    /// Exists without following a final symlink, so a dangling link still counts.
    static func itemExists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    }
    static func isSymlink(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
    static func validatePath(_ path: String, kind: UninstallArtifact.Kind, home: String) throws {
        guard path.hasPrefix("/"), !path.contains("\n"), !path.contains("\r") else { throw ApplicationError.changedPath(path) }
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
            guard kind != .sharedData, path.hasPrefix(home + "/Library/"), !path.contains("/Group Containers/"), !path.contains("/Keychains/") else { throw ApplicationError.changedPath(path) }
        }
    }
    public static func prepare(applications: [InstalledApplication], allApplications: [InstalledApplication], home: String = FileManager.default.homeDirectoryForCurrentUser.path) throws -> UninstallPlan {
        guard !applications.isEmpty, applications.allSatisfy(\.removable) else { throw ApplicationError.protectedApplication }
        let home = physicalPath(home), fm = FileManager.default
        let selectedPaths = Set(applications.map(\.path))
        let kept = Set(allApplications.filter { !selectedPaths.contains($0.path) }.compactMap(\.bundleID))
        var artifacts: [String: UninstallArtifact] = [:]
        var skipped: [SkippedPath] = []
        func add(_ path: String, title: String, kind: UninstallArtifact.Kind, owner: String, note: String) throws {
            try Task.checkCancellation()
            guard itemExists(path) else { return }
            do {
                if kind != .sharedData { try validatePath(path, kind: kind, home: home) }
                let identity = try identity(path)
                var owners = artifacts[path]?.owners ?? []
                owners.insert(owner)
                let result = try ProcessRunner.run("/usr/bin/du", ["-skx", path], timeout: 60)
                let size = result.code == 0 ? result.output.split(whereSeparator: \.isWhitespace).first.flatMap { Int64($0) }.map { $0 * 1024 } : nil
                artifacts[path] = .init(path: path, title: title, kind: kind, owners: owners, size: size, note: note, fileNumber: identity.0, deviceNumber: identity.1)
            } catch { skipped.append(.init(path: path, reason: error.localizedDescription)) }
        }
        let knownSupport: [String: String] = [
            "com.google.Chrome": "Google/Chrome", "com.microsoft.edgemac": "Microsoft Edge", "org.mozilla.firefox": "Firefox",
            "com.microsoft.VSCode": "Code", "com.todesktop.230313mzl4w4u92": "Cursor", "com.hnc.Discord": "discord",
            "com.tinyspeck.slackmacgap": "Slack", "com.spotify.client": "Spotify", "com.postmanlabs.mac": "Postman"
        ]
        let keptNames = Set(allApplications.filter { !selectedPaths.contains($0.path) }
            .flatMap { [$0.name, URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent] })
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
                let note = "Khớp chính xác bundle ID \(id) của thành phần đi kèm \(app.name)."
                for (relative, title) in data {
                    try add(library + relative.replacingOccurrences(of: bid, with: id), title: title + " (thành phần đi kèm)", kind: .exactData, owner: bid, note: note)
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
                        try add(path, title: folder, kind: .exactData, owner: bid, note: "Nằm trong bundle ID \(parent) của \(app.name).")
                    }
                }
            }
            // Crash reports, named after the executable of the app or of a helper it ships.
            let executables = Set(([ApplicationInventory.read(app.path)?["CFBundleExecutable"] as? String] + embedded.map(\.executable)).compactMap { $0 })
                .filter { !$0.isEmpty && !$0.contains("/") && !$0.hasPrefix(".") && !keptNames.contains($0) }
            let crashNote = "Báo cáo sự cố của \(app.name). Không chứa dữ liệu cá nhân của bạn."
            let crashReporter = library + "Application Support/CrashReporter"
            for file in (try? fm.contentsOfDirectory(atPath: crashReporter)) ?? [] where file.hasSuffix(".plist") {
                guard let exe = executables.first(where: { file.hasPrefix($0 + "_") }) else { continue }
                if UUID(uuidString: String(file.dropFirst(exe.count + 1).dropLast(6))) != nil {
                    try add(crashReporter + "/" + file, title: "Báo cáo sự cố", kind: .exactData, owner: bid, note: crashNote)
                }
            }
            let diagnostics = library + "Logs/DiagnosticReports"
            for file in (try? fm.contentsOfDirectory(atPath: diagnostics)) ?? []
            where [".ips", ".crash", ".hang", ".spin", ".diag"].contains(where: { file.hasSuffix($0) }) {
                // "<Executable>-2026-01-02-030405.ips" or "<Executable>_2026-01-02-030405_host.crash"
                guard executables.contains(where: { exe in
                    (file.hasPrefix(exe + "-") || file.hasPrefix(exe + "_")) && file.dropFirst(exe.count + 1).first?.isNumber == true
                }) else { continue }
                try add(diagnostics + "/" + file, title: "Báo cáo sự cố", kind: .exactData, owner: bid, note: crashNote)
            }
            // Browser plug-ins: a bundle under the app's ID, or a link into the app or its data.
            let plugIns = library + "Internet Plug-Ins"
            let supportRoots = names.map { library + "Application Support/" + $0 + "/" }
            for entry in (try? fm.contentsOfDirectory(atPath: plugIns)) ?? [] {
                let path = plugIns + "/" + entry
                if isSymlink(path) {
                    guard let target = try? fm.destinationOfSymbolicLink(atPath: path), target.hasPrefix("/") else { continue }
                    let intoApp = target.hasPrefix(app.path + "/"), intoSupport = supportRoots.contains { target.hasPrefix($0) }
                    guard intoApp || intoSupport else { continue }
                    // A dangling link is junk; a live link into name-matched data needs review.
                    let kind: UninstallArtifact.Kind = intoApp || !itemExists(target) ? .exactData : .reviewData
                    try add(path, title: "Plug-in trình duyệt", kind: kind, owner: bid, note: "Liên kết tới \(target).")
                } else if let id = ApplicationInventory.read(path)?["CFBundleIdentifier"] as? String, id == bid || owned.contains(where: { id.hasPrefix($0 + ".") }), !ownedByKept(id) {
                    try add(path, title: "Plug-in trình duyệt", kind: .exactData, owner: bid, note: "Plug-in có bundle ID \(id) của \(app.name).")
                }
            }
        }
        for app in applications {
            try add(app.path, title: app.name, kind: .application, owner: app.bundleID ?? app.path, note: "Bundle ứng dụng")
            guard let bid = app.bundleID, validBundleID(bid) else { continue }
            let note = "Khớp chính xác bundle ID \(bid). Có thể chứa tài khoản, cấu hình hoặc dữ liệu cá nhân."
            let data: [(String, String)] = [
                ("Caches/\(bid)", "Cache"), ("Application Support/\(bid)", "Dữ liệu hỗ trợ"),
                ("Preferences/\(bid).plist", "Cài đặt"), ("Preferences/\(bid).plist.lockfile", "Khóa cài đặt"),
                ("Logs/\(bid)", "Logs"), ("Saved Application State/\(bid).savedState", "Trạng thái cửa sổ"),
                ("HTTPStorages/\(bid)", "HTTP storage"), ("HTTPStorages/\(bid).binarycookies", "Cookies"),
                ("WebKit/\(bid)", "WebKit"), ("Containers/\(bid)", "Dữ liệu sandbox"),
                ("Application Scripts/\(bid)", "Script ứng dụng")
            ]
            if kept.contains(bid) {
                skipped.append(.init(path: app.path, reason: "Giữ dữ liệu liên quan vì còn bản cài khác dùng bundle ID \(bid)."))
                continue
            }
            for (relative, title) in data { try add(home + "/Library/" + relative, title: title, kind: .exactData, owner: bid, note: note) }
            let basename = URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent
            let names = Set([app.name, basename].filter { !$0.isEmpty && !$0.contains("/") && !$0.contains("\n") && !$0.hasPrefix(".") })
            for name in names {
                for base in ["Application Support", "Caches", "Logs"] {
                    let path = home + "/Library/" + base + "/" + name
                    if artifacts[path] == nil { try add(path, title: base, kind: .reviewData, owner: bid, note: "Chỉ khớp tên ứng dụng; có thể dùng chung. Mặc định không chọn.") }
                }
            }
            if let support = knownSupport[bid] {
                let path = home + "/Library/Application Support/" + support
                if artifacts[path] == nil { try add(path, title: "Hồ sơ và dữ liệu ứng dụng", kind: .reviewData, owner: bid, note: "Hồ sơ của \(app.name), có thể chứa dữ liệu cá nhân. Chỉ chọn khi bạn muốn xóa cả hồ sơ.") }
            }
            try addLeftovers(of: app, bid: bid, data: data, names: names)
            // ByHost preferences have an exact bundle-ID prefix followed by the host UUID.
            let byHost = home + "/Library/Preferences/ByHost"
            for file in (try? fm.contentsOfDirectory(atPath: byHost)) ?? [] where file.hasPrefix(bid + ".") && file.hasSuffix(".plist") {
                let suffix = String(file.dropFirst(bid.count + 1).dropLast(6))
                if UUID(uuidString: suffix) != nil { try add(byHost + "/" + file, title: "Cài đặt theo máy", kind: .exactData, owner: bid, note: note) }
            }
        }
        guard applications.allSatisfy({ artifacts[$0.path] != nil }) else { throw ApplicationError.invalidSelection }
        return .init(applications: applications, artifacts: artifacts.values.sorted {
            if $0.kind == .application && $1.kind != .application { return true }
            if $1.kind == .application && $0.kind != .application { return false }
            return $0.path < $1.path
        }, skipped: skipped, home: home, keptBundleIDs: kept)
    }
    /// Bundles an app ships inside itself (login items, helpers, extensions, XPC services).
    static func embeddedBundles(in appPath: String) -> [(id: String?, executable: String?)] {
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
            if found.count >= 64 { break }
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
        case .protectedApplication: return "Không thể gỡ ứng dụng hệ thống hoặc Deep Clean đang dùng."
        case .invalidSelection: return "Lựa chọn gỡ không hợp lệ. Hãy rà lại dữ liệu liên quan."
        case .changedPath(let path): return "Đường dẫn đã thay đổi, là symlink hoặc ngoài phạm vi được phép: \(path)"
        case .sharedData(let path): return "Còn ứng dụng dùng chung dữ liệu này, đã từ chối gỡ: \(path)"
        }
    }
}
