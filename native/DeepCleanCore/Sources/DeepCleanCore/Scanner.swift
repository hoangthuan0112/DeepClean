import Foundation

public struct ScanConfiguration: Sendable {
    public var home: URL
    public var roots: [URL]
    public var includeGlobal: Bool
    public var minimumBytes: Int64
    public var maxDepth: Int
    /// nil: NVM_DIR từ môi trường, nếu không có thì <home>/.nvm.
    public var nvmDirectory: String?
    public var tools: ToolEnvironment
    /// Ghi đè ngưỡng tối thiểu của các mục gói/model (mặc định 30–200 MB tùy loại). Dùng cho test.
    public var installedMinimumBytes: Int64?
    /// Thư mục tạm của người dùng ($TMPDIR) cho quy tắc dùng __DC_TMP__. nil: NSTemporaryDirectory().
    public var temporaryDirectory: String?
    /// Quét chuyên sâu: thêm các quy tắc ngoài home ($TMPDIR, /Applications). Mặc định tắt.
    public var deepScan: Bool
    /// Quét cả Desktop, Documents và Downloads khi quét từ home. Mặc định tắt vì macOS sẽ hỏi quyền.
    public var includePromptFolders: Bool
    /// Cách hỏi hệ thống về phiên Claude Code đang chạy và tệp đang mở (test thay bằng bản giả).
    public var claudeProbe: ClaudePluginCache.Probe
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, roots: [URL]? = nil, includeGlobal: Bool = true, minimumBytes: Int64 = mebibyte, maxDepth: Int = 14, nvmDirectory: String? = nil,
                tools: ToolEnvironment = .system, installedMinimumBytes: Int64? = nil, temporaryDirectory: String? = nil, deepScan: Bool = false,
                includePromptFolders: Bool = false, claudeProbe: ClaudePluginCache.Probe = .system) {
        self.home = URL(fileURLWithPath: physicalPath(home.path)); self.roots = (roots ?? [home]).map { URL(fileURLWithPath: physicalPath($0.path)) }; self.includeGlobal = includeGlobal; self.minimumBytes = minimumBytes
        self.maxDepth = maxDepth; self.nvmDirectory = nvmDirectory; self.tools = tools; self.installedMinimumBytes = installedMinimumBytes
        self.temporaryDirectory = temporaryDirectory; self.deepScan = deepScan; self.includePromptFolders = includePromptFolders
        self.claudeProbe = claudeProbe
    }
}

/// A new instance owns each scan. All filesystem work runs on a worker task.
public final class Scanner {
    let config: ScanConfiguration
    let catalog: RuleCatalog
    let fm = FileManager.default
    var candidates: [String: ScanItem] = [:]
    var thresholds: [String: Int64] = [:]
    /// Mục đã có dung lượng từ chính công cụ (vd `ollama list`) — không chạy du.
    var presized: Set<String> = []
    var skipped: [SkippedPath] = []
    var visited = 0
    let onProgress: @Sendable (ScanProgress) -> Void
    let lockfiles = ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb", "bun.lock", "npm-shrinkwrap.json"]
    /// Thư mục macOS bảo vệ bằng hộp thoại xin quyền (TCC). Khi quét từ home, chúng bị bỏ qua;
    /// muốn quét thì người dùng tự chọn qua "Chọn thư mục" (chọn qua NSOpenPanel không bị hỏi quyền).
    public static let promptFolders = ["Desktop", "Documents", "Downloads"]
    var tooDeep: [String] = []
    var tooDeepCount = 0

    public init(configuration: ScanConfiguration = .init(), onProgress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) throws {
        config = configuration; catalog = try RuleCatalog.load(home: configuration.home.path, temp: configuration.temporaryDirectory ?? NSTemporaryDirectory()); self.onProgress = onProgress
    }
    func report(_ message: String, phase: ScanPhase, fraction: Double? = nil, measuredBytes: Int64 = 0) {
        let counts = Dictionary(grouping: candidates.values, by: \.scope).mapValues(\.count)
        onProgress(.init(message, visited: visited, found: candidates.count, fraction: fraction,
                         phase: phase, counts: counts, measuredBytes: measuredBytes,
                         includedScopes: config.includeGlobal ? [.global, .installed, .project] : [.project]))
    }
    func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }
    func values(_ url: URL) -> URLResourceValues? { try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeIdentifierKey, .contentModificationDateKey]) }
    func directory(_ url: URL) -> Bool {
        guard let v = values(url) else { return false }; return v.isDirectory == true && v.isSymbolicLink != true
    }
    func subdirs(_ path: String) -> [URL] {
        ((try? fm.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []).filter(directory)
    }
    /// Đường dẫn động của quy tắc có `subdirsOf`: thư mục con khớp `subdirPrefix` và `subdirPattern` (regex); với `subdirVersion`
    /// chỉ lấy bản số lớn nhất ("latest") hoặc các bản còn lại ("older"); `subdirInner` trỏ vào bên trong.
    func subdirPaths(_ rule: Rule) -> [String] {
        guard let parent = rule.subdirsOf else { return [] }
        let prefix = rule.subdirPrefix ?? ""
        let pattern = rule.subdirPattern.flatMap { try? NSRegularExpression(pattern: $0) }
        var dirs = subdirs(parent).map(\.path).filter { path in
            let name = (path as NSString).lastPathComponent
            return name.hasPrefix(prefix) && pattern.map { $0.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil } != false
        }
        if let mode = rule.subdirVersion {
            func version(_ path: String) -> Int? { Int(String((path as NSString).lastPathComponent.dropFirst(prefix.count))) }
            dirs = dirs.filter { version($0) != nil }
            let latest = dirs.compactMap(version).max()
            dirs = dirs.filter { (version($0) == latest) == (mode == "latest") }
        }
        guard let inner = rule.subdirInner else { return dirs }
        return dirs.flatMap { dir in inner.map { dir + "/" + $0 } }
    }
    func has(_ directory: String, _ names: [String]) -> Bool { names.contains { exists(directory + "/" + $0) } }
    /// Thư mục cha có tệp nào kết thúc bằng một trong các hậu tố không (vd `.xcodeproj`).
    func hasSuffix(_ directory: String, _ suffixes: [String]) -> Bool {
        let entries = (try? fm.contentsOfDirectory(atPath: directory)) ?? []
        return entries.contains { entry in suffixes.contains { entry.hasSuffix($0) } }
    }
    func projectHas(_ parent: String, _ names: [String]) -> Bool {
        var d = parent
        for _ in 0..<6 {
            guard d.hasPrefix(config.home.path + "/") else { return false }
            if has(d, names) { return true }
            d = (d as NSString).deletingLastPathComponent
        }
        return false
    }
    func clean(_ rule: Rule, _ path: String, parent: String?) -> CleanAction {
        if let official = rule.official {
            let bin = official.requires.flatMap(config.tools.which)
            let localAvailable: Bool = {
                guard let local = official.local, let parent else { return false }
                return fm.isExecutableFile(atPath: parent + "/node_modules/.bin/" + local)
            }()
            let wrapperAvailable: Bool = {
                guard let file = official.projectFile, let parent else { return false }
                return fm.isExecutableFile(atPath: parent + "/" + file)
            }()
            if bin != nil || localAvailable || wrapperAvailable {
                var command = official.cmd.replacingOccurrences(of: "'__DC_PATH__'", with: shellQuote(path))
                // Pin the executable discovered during scanning, including version-manager installs.
                if let tool = official.requires, let bin, command.hasPrefix(tool + " ") {
                    command = shellQuote(bin) + command.dropFirst(tool.count)
                }
                if localAvailable, let parent, let name = official.local {
                    command = shellQuote(parent + "/node_modules/.bin/" + name) + " " + command.components(separatedBy: " ").dropFirst(3).joined(separator: " ")
                }
                return .init(kind: .official, command: command, cwd: parent)
            }
        }
        if rule.manualAllowed == false {
            if let guide = rule.guide { return .init(kind: .guide, command: localizedRule(guide)) }
            return .init(kind: .unavailable, command: localized("Cần cài \(rule.official?.requires ?? rule.tool) để dọn bằng lệnh chính thức."))
        }
        return .init(kind: .manual, command: "rm -rf -- " + shellQuote(path), prelude: rule.prelude)
    }
    func add(_ item: ScanItem, minimum: Int64? = nil) {
        candidates[item.id] = item
        if let minimum { thresholds[item.id] = config.installedMinimumBytes ?? minimum }
    }
    func item(_ rule: Rule, path: String, parent: String? = nil) -> ScanItem {
        let locked = rule.id == "node_modules" && parent.map { projectHas($0, lockfiles) } == true
        var impact = locked ? rule.lockedImpact ?? rule.impact : rule.impact
        if locked, let parent, !projectHas(parent, ["pnpm-lock.yaml"]) {
            impact = impact.components(separatedBy: " Dự án dùng pnpm:").first ?? impact
        }
        // Dịch sau khi cắt: bảng Rules có cả bản đầy đủ lẫn phần trước " Dự án dùng pnpm:".
        var found = ScanItem(ruleID: rule.id, title: localizedRule(rule.title), tool: rule.tool, path: path,
                             scope: parent == nil ? .global : .project, category: locked ? rule.lockedCategory ?? rule.category : rule.category,
                             impact: localizedRule(impact), clean: clean(rule, path, parent: parent))
        found.permanent = rule.permanent
        return found
    }
    func evaluate(_ url: URL, parent: URL) -> ScanItem? {
        for rule in catalog.project where rule.matches(name: url.lastPathComponent) {
            if let inside = rule.inside, !has(url.path, inside) { continue }
            if let markers = rule.markers, !markers.isEmpty, !has(parent.path, markers) { continue }
            if let suffixes = rule.markerSuffixes, !suffixes.isEmpty, !hasSuffix(parent.path, suffixes) { continue }
            if let exclusions = rule.excludeIfMarkers, has(parent.path, exclusions) { continue }
            return item(rule, path: url.path, parent: parent.path)
        }
        return nil
    }
    public func scan() throws -> ScanResult {
        try Task.checkCancellation()
        skipped = catalog.skipped.map { .init(path: $0.path, reason: localizedRule($0.reason)) }
        if config.includeGlobal {
            report(localized("Kiểm tra cache toàn cục"), phase: .global)
            for rule in catalog.global where rule.deep != true || config.deepScan {
                try Task.checkCancellation()
                for path in (rule.paths ?? []) + subdirPaths(rule) where directory(URL(fileURLWithPath: path)) { add(item(rule, path: path)) }
            }
            report(localized("Kiểm tra gói và phiên bản đã cài"), phase: .installed)
            try collectInstalled()
            report(localized("Kiểm tra model AI và công cụ CLI"), phase: .installed)
            try collectAIModels()
            try collectToolInstalls()
            report(localized("Kiểm tra cache chưa có quy tắc và lịch sử phiên AI"), phase: .installed)
            try collectOtherCaches()
            try collectAISessions()
            try collectClaudePlugins()
            try collectUnknownLarge()
        }
        let names = Set(catalog.project.flatMap { $0.names ?? [] })
        let patterned = catalog.project.filter { $0.namePrefixes?.isEmpty == false || $0.nameSuffixes?.isEmpty == false }
        func named(_ name: String) -> Bool { names.contains(name) || patterned.contains { $0.matches(name: name) } }
        let blocked = Set(catalog.neverDescend)
        let forbiddenNames = Set(catalog.neverNames)
        let promptPaths = config.includePromptFolders ? [] : Set(Self.promptFolders.map { config.home.path + "/" + $0 })
        func walk(_ dir: URL, depth: Int, volume: String?) throws {
            try Task.checkCancellation()
            guard depth <= config.maxDepth else {
                // Không bỏ qua trong im lặng: ghi lại để người dùng biết còn chỗ chưa quét.
                tooDeepCount += 1
                if tooDeep.count < 20 { tooDeep.append(dir.path) }
                return
            }
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeIdentifierKey])
            } catch {
                skipped.append(.init(path: dir.path, reason: localized("Không đọc được thư mục: \(error.localizedDescription)"))); return
            }
            visited += 1
            if visited % 100 == 0 { report(displayPath(dir.path, home: config.home.path), phase: .projects) }
            for child in children {
                try Task.checkCancellation()
                guard let v = values(child), v.isDirectory == true, v.isSymbolicLink != true else { continue }
                if let volume, let childVolume = v.volumeIdentifier, String(describing: childVolume) != volume { continue }
                let name = child.lastPathComponent
                if blocked.contains(child.path) || forbiddenNames.contains(name) || catalog.neverSuffix.contains(where: name.hasSuffix) { continue }
                if dir.path == config.home.path && name.hasPrefix(".") { continue }
                if promptPaths.contains(child.path) {
                    skipped.append(.init(path: child.path, reason: localized("macOS sẽ hỏi quyền truy cập thư mục này — đã bỏ qua. Bật \"Quét cả Desktop, Documents và Downloads\" trong Cài đặt, hoặc dùng \"Chọn thư mục\" để quét dự án bên trong.")))
                    continue
                }
                if named(name) {
                    if let found = evaluate(child, parent: dir) { add(found); continue }
                    if name == "node_modules" || name.hasPrefix(".") { continue }
                }
                try walk(child, depth: depth + 1, volume: volume)
            }
        }
        report(localized("Tìm thư mục dự án"), phase: .projects)
        for root in config.roots {
            guard directory(root) else { continue }
            guard root.path == config.home.path || root.path.hasPrefix(config.home.path + "/"),
                  !blocked.contains(where: { root.path == $0 || root.path.hasPrefix($0 + "/") }) else {
                skipped.append(.init(path: root.path, reason: localized("Ngoài phạm vi home hoặc thuộc thư mục được bỏ qua."))); continue
            }
            try walk(root, depth: 0, volume: values(root)?.volumeIdentifier.map { String(describing: $0) })
        }
        for path in tooDeep {
            skipped.append(.init(path: path, reason: localized("Sâu hơn \(config.maxDepth) cấp thư mục — không quét tiếp bên trong.")))
        }
        if tooDeepCount > tooDeep.count {
            skipped.append(.init(path: config.home.path, reason: localized("Còn \(tooDeepCount - tooDeep.count) thư mục khác sâu hơn \(config.maxDepth) cấp không được quét.")))
        }
        var sized: [ScanItem] = []
        let list = Array(candidates.values)
        for (index, var item) in list.enumerated() {
            try Task.checkCancellation()
            report(localized("Đo \(displayPath(item.path, home: config.home.path))"), phase: .sizing, fraction: Double(index) / Double(max(1, list.count)), measuredBytes: uniqueBytes(sized))
            if presized.contains(item.id) {
                item.modifiedAt = values(URL(fileURLWithPath: item.path))?.contentModificationDate
                if item.size >= (thresholds[item.id] ?? config.minimumBytes) { sized.append(item) }
                continue
            }
            guard let measured = try Self.measure(item.path) else {
                skipped.append(.init(path: item.path, reason: localized("Không đo được dung lượng (quyền truy cập hoặc hết thời gian)."))); continue
            }
            item.size = measured.bytes
            // du vẫn in tổng phần đọc được khi gặp thư mục con bị chặn: giữ mục, đánh dấu "ít nhất".
            item.partialSize = measured.complete ? nil : true
            item.modifiedAt = values(URL(fileURLWithPath: item.path))?.contentModificationDate
            if item.size >= (thresholds[item.id] ?? config.minimumBytes) { sized.append(item) }
        }
        try Task.checkCancellation()
        report(localized("Đã đo xong dung lượng"), phase: .sizing, fraction: 1, measuredBytes: uniqueBytes(sized))
        return ScanResult(items: sized.sorted { $0.size > $1.size }, skipped: skipped, visited: visited)
    }
    /// Dung lượng thật trên đĩa bằng `du -skx`. `complete == false` khi du báo lỗi
    /// (thường là thư mục con không có quyền đọc) nhưng vẫn in được tổng phần đọc được.
    static func measure(_ path: String) throws -> (bytes: Int64, complete: Bool)? {
        let result = try ProcessRunner.run("/usr/bin/du", ["-skx", path], timeout: 600)
        if result.timedOut { return nil }
        // Dòng tổng là dòng cuối có dạng "<kb>\t<path>"; thông báo lỗi của du nằm ở các dòng khác.
        let total = result.output.split(separator: "\n").reversed().first { $0.hasSuffix("\t" + path) }
        guard let total, let first = total.split(separator: "\t").first, let kb = Int64(first) else { return nil }
        return (kb * 1024, result.code == 0)
    }
    /// Các bản Node không được gợi ý gỡ: bản mặc định của nvm và bản đang có trên PATH.
    /// App mở từ Finder không có biến môi trường của nvm nên `node --version` có thể trỏ tới
    /// một bản Node khác (vd Homebrew) — vì vậy phải hỏi chính nvm.
    static func protectedNodeVersions(nvmDirectory: String, tools: ToolEnvironment = .system) -> Set<String> {
        var versions = Set<String>()
        if FileManager.default.fileExists(atPath: nvmDirectory + "/nvm.sh"),
           let result = try? ProcessRunner.run("/bin/bash", ["-c", "export NVM_DIR=\(shellQuote(nvmDirectory)); . \"$NVM_DIR/nvm.sh\" --no-use >/dev/null 2>&1; nvm version default"], timeout: 30),
           result.code == 0 {
            let v = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.hasPrefix("v") { versions.insert(v) }
        }
        if let current = tools.capture("node", ["--version"]) { versions.insert(current) }
        return versions
    }
    func collectInstalled() throws {
        let home = config.home.path
        let nvm = config.nvmDirectory ?? ProcessInfo.processInfo.environment["NVM_DIR"] ?? home + "/.nvm"
        let versions = subdirs(nvm + "/versions/node")
        let keep = versions.isEmpty ? [] : Self.protectedNodeVersions(nvmDirectory: nvm, tools: config.tools)
        for version in versions {
            try Task.checkCancellation()
            let name = version.lastPathComponent
            if !keep.contains(name) {
                let available = exists(nvm + "/nvm.sh")
                add(.init(ruleID: "nvm-version", title: "Node \(name) (nvm)", tool: "nvm", path: version.path, scope: .installed, category: .review,
                          impact: localized("Gỡ phiên bản Node cùng các gói global của phiên bản này. Dự án dùng phiên bản này cần nvm install lại."),
                          clean: .init(kind: available ? .official : .unavailable, command: available ? "export NVM_DIR=\(shellQuote(nvm)); . \"$NVM_DIR/nvm.sh\" && nvm uninstall \(shellQuote(name))" : localized("Không tìm thấy nvm.sh"))), minimum: 30 * mebibyte)
            }
        }
        let prefixes = versions.map(\.path) + ["/opt/homebrew", "/usr/local"]
        for prefix in prefixes {
            var packages: [URL] = []
            for dir in subdirs(prefix + "/lib/node_modules") {
                if dir.lastPathComponent.hasPrefix("@") { packages += subdirs(dir.path) } else { packages.append(dir) }
            }
            for package in packages {
                let base = package.lastPathComponent
                if ["npm", "corepack"].contains(base) { continue }
                let parent = package.deletingLastPathComponent().lastPathComponent
                let name = parent.hasPrefix("@") ? parent + "/" + base : base
                let bin = prefix + "/bin/npm"
                let canRun = fm.isExecutableFile(atPath: bin)
                add(.init(ruleID: "npm-global", title: "\(name) (npm -g)", tool: "npm", path: package.path, scope: .installed, category: .review,
                          impact: localized("CLI cài toàn cục tại \(displayPath(prefix)). Gỡ đi thì lệnh của gói không còn dùng được."),
                          clean: .init(kind: canRun ? .official : .unavailable, command: canRun ? "PATH=\(shellQuote(prefix + "/bin")):\"$PATH\" \(shellQuote(bin)) uninstall -g --prefix \(shellQuote(prefix)) \(shellQuote(name))" : localized("Không tìm thấy npm của phiên bản này."))), minimum: 30 * mebibyte)
            }
        }
        if let brew = config.tools.which("brew"), let prefix = config.tools.capture("brew", ["--prefix"]) {
            let leaves = Set((config.tools.capture("brew", ["leaves"]) ?? "").split(separator: "\n").map { String($0).components(separatedBy: "/").last! })
            for dir in subdirs(prefix + "/Cellar") {
                try Task.checkCancellation()
                let name = dir.lastPathComponent, leaf = leaves.contains(dir.lastPathComponent)
                add(.init(ruleID: "brew-formula", title: "\(name) (Homebrew)", tool: "brew", path: dir.path, scope: .installed, category: .review,
                          impact: leaf ? localized("Gói Homebrew không được formula khác tham chiếu. Gỡ đi có thể ảnh hưởng dự án đang dùng lệnh này.") : localized("Đang là phụ thuộc của formula khác; không tự gỡ."),
                          clean: .init(kind: leaf ? .official : .unavailable, command: leaf ? "\(shellQuote(brew)) uninstall \(shellQuote(name))" : localized("Đang là phụ thuộc của gói khác."))), minimum: 100 * mebibyte)
            }
        }
        for base in ["iOS", "watchOS", "tvOS", "visionOS"] {
            for dir in subdirs(home + "/Library/Developer/Xcode/\(base) DeviceSupport") {
                add(.init(ruleID: "xcode-device-support", title: "\(base) DeviceSupport \(dir.lastPathComponent)", tool: "xcode", path: dir.path, scope: .global, category: .safe,
                          impact: localized("Symbol từ thiết bị thật. Xcode sẽ copy lại khi kết nối thiết bị cùng phiên bản."), clean: .init(kind: .manual, command: "rm -rf -- " + shellQuote(dir.path))), minimum: 30 * mebibyte)
            }
        }
        for dir in subdirs(home + "/.pyenv/versions") {
            let name = dir.lastPathComponent, bin = config.tools.which("pyenv")
            add(.init(ruleID: "pyenv-version", title: "Python \(name) (pyenv)", tool: "pyenv", path: dir.path, scope: .installed, category: .review,
                      impact: localized("Gỡ Python cùng các gói cài trong phiên bản này; cần cài lại để dùng."),
                      clean: .init(kind: bin == nil ? .unavailable : .official, command: bin.map { shellQuote($0) + " uninstall -f " + shellQuote(name) } ?? localized("Cần cài pyenv."))), minimum: 30 * mebibyte)
        }
        let known = Set(catalog.global.flatMap { $0.paths ?? [] })
        for dir in subdirs(home + "/.cache") where !known.contains(dir.path) && !["node", "lm-studio"].contains(dir.lastPathComponent) {
            add(.init(ruleID: "xdg-cache", title: "~/.cache/" + dir.lastPathComponent, tool: "cache", path: dir.path, scope: .global, category: .review,
                      impact: localized("Cache chưa có quy tắc riêng. Kiểm tra công cụ tạo ra trước khi xóa."), clean: .init(kind: .manual, command: "rm -rf -- " + shellQuote(dir.path))), minimum: 50 * mebibyte)
        }
    }
}
