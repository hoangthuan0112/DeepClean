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
            guard FileManager.default.fileExists(atPath: artifact.path) else { continue }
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
    static func validatePath(_ path: String, kind: UninstallArtifact.Kind, home: String) throws {
        guard path.hasPrefix("/"), !path.contains("\n"), !path.contains("\r"), physicalPath(path) == path else { throw ApplicationError.changedPath(path) }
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
            guard fm.fileExists(atPath: path) else { return }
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
        for app in applications {
            try add(app.path, title: app.name, kind: .application, owner: app.bundleID ?? app.path, note: "Bundle ứng dụng")
            guard let bid = app.bundleID, validBundleID(bid) else { continue }
            let note = "Khớp chính xác bundle ID \(bid). Có thể chứa tài khoản, cấu hình hoặc dữ liệu cá nhân."
            let data: [(String, String)] = [
                ("Caches/\(bid)", "Cache"), ("Application Support/\(bid)", "Dữ liệu hỗ trợ"),
                ("Preferences/\(bid).plist", "Cài đặt"), ("Preferences/\(bid).plist.lockfile", "Khóa cài đặt"),
                ("Logs/\(bid)", "Logs"), ("Saved Application State/\(bid).savedState", "Trạng thái cửa sổ"),
                ("HTTPStorages/\(bid)", "HTTP storage"), ("HTTPStorages/\(bid).binarycookies", "Cookies"),
                ("WebKit/\(bid)", "WebKit"), ("Containers/\(bid)", "Dữ liệu sandbox")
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
