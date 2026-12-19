import Foundation

/// Bản plugin cũ trong cache của Claude Code: `~/.claude/plugins/cache/<marketplace>/<plugin>/<version>`.
///
/// Claude Code giữ lại mọi bản plugin từng cài. Mục này chỉ cho xóa một bản khi có ĐỦ bằng chứng
/// rằng không phiên Claude Code nào còn dùng nó; thiếu hoặc không đọc được bằng chứng nào thì giữ lại
/// (fail-closed). Một bản được xóa khi đồng thời:
/// 1. `installed_plugins.json` đọc được, đúng định dạng đã biết (version 2), và bản này không nằm
///    trong bất kỳ bản ghi nào (mọi phạm vi user/project/local) — so khớp cả đường dẫn thật lẫn
///    đuôi `<marketplace>/<plugin>/<version>`, không phân biệt hoa thường;
/// 2. plugin vẫn còn một bản đang cài (plugin đã gỡ thì giữ nguyên, người dùng có thể cài lại);
/// 3. Claude Code đã đánh dấu bản này là cũ (`.orphaned_at`) từ ít nhất `orphanAge` trước;
/// 4. thư mục khóa `.in_use` trống;
/// 5. không tiến trình nào mở tệp hay đứng (cwd) trong thư mục (lsof);
/// 6. mọi tiến trình Claude Code đang chạy đều khởi động SAU thời điểm bản này bị đánh dấu cũ
///    (phiên mở từ trước có thể vẫn nạp bản cũ).
/// Các điều kiện 1, 4, 5 được kiểm tra lại trong script ngay trước lệnh xóa, và toàn bộ được kiểm
/// tra lại khi bấm chạy (`CleanupPlan.run`).
public enum ClaudePluginCache {
    public static let versionRule = "claude-plugin-version"
    public static let tempRule = "claude-plugin-temp"
    public static let rules: Set<String> = [versionRule, tempRule]
    /// Bản bị đánh dấu cũ chưa đủ lâu thì giữ lại.
    public static let orphanAge: TimeInterval = 3 * 86_400
    /// Thư mục clone tạm `temp_*` mới hơn mức này có thể đang được tải.
    public static let tempAge: TimeInterval = 86_400
    static let tempPrefix = "temp_"
    static let lockDirectory = ".in_use"
    static let orphanedFile = ".orphaned_at"

    public struct RunningProcess: Sendable, Equatable {
        public let pid: Int32
        public let started: Date
        public init(pid: Int32, started: Date) { self.pid = pid; self.started = started }
    }

    /// Những gì phải hỏi hệ thống. Tách ra để test giả lập được.
    public struct Probe: Sendable {
        /// Tiến trình Claude Code đang chạy. nil: không đọc được → coi như không an toàn.
        public var claudeProcesses: @Sendable () -> [RunningProcess]?
        /// Có tiến trình nào mở tệp trong thư mục không. nil: không xác định được → coi như có.
        public var hasOpenFiles: @Sendable (String) -> Bool?
        public var now: @Sendable () -> Date
        public init(claudeProcesses: @escaping @Sendable () -> [RunningProcess]?, hasOpenFiles: @escaping @Sendable (String) -> Bool?, now: @escaping @Sendable () -> Date = { Date() }) {
            self.claudeProcesses = claudeProcesses; self.hasOpenFiles = hasOpenFiles; self.now = now
        }
        public static let system = Probe(claudeProcesses: ClaudePluginCache.systemClaudeProcesses, hasOpenFiles: ClaudePluginCache.systemHasOpenFiles)
    }

    public enum Verdict: Equatable, Sendable {
        case deletable
        case kept(String)
        public var reason: String? { if case .kept(let reason) = self { return reason }; return nil }
    }

    // MARK: - Đường dẫn

    public static func pluginsDirectory(home: String) -> String { home + "/.claude/plugins" }
    public static func cacheDirectory(home: String) -> String { pluginsDirectory(home: home) + "/cache" }
    public static func installedFile(home: String) -> String { pluginsDirectory(home: home) + "/installed_plugins.json" }

    /// Khóa so khớp: chuẩn hóa và không phân biệt hoa thường (APFS mặc định không phân biệt).
    static func key(_ path: String) -> String { (path as NSString).standardizingPath.lowercased() }
    /// `<marketplace>/<plugin>/<version>` viết thường, để khớp cả khi bản ghi dùng tiền tố khác (symlink, CLAUDE_CONFIG_DIR).
    static func tail(_ path: String) -> String? {
        let parts = (path as NSString).standardizingPath.split(separator: "/")
        guard parts.count >= 3 else { return nil }
        return parts.suffix(3).joined(separator: "/").lowercased()
    }

    // MARK: - installed_plugins.json

    public struct Installed: Sendable {
        var paths: Set<String> = []
        var tails: Set<String> = []
        /// "<marketplace>/<plugin>" viết thường của các plugin còn bản đang cài.
        var plugins: Set<String> = []
        func contains(_ path: String) -> Bool {
            paths.contains(key(path)) || paths.contains(key(physicalPath(path))) || tail(path).map(tails.contains) == true
        }
    }

    /// nil khi tệp không đọc được hoặc khác định dạng đã biết: khi đó không bản nào được xóa.
    public static func readInstalled(_ file: String) -> Installed? {
        guard let data = FileManager.default.contents(atPath: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["version"] as? NSNumber)?.intValue == 2,
              let plugins = root["plugins"] as? [String: Any] else { return nil }
        var installed = Installed()
        for (_, value) in plugins {
            guard let records = value as? [Any] else { return nil }
            for record in records {
                guard let fields = record as? [String: Any], let path = fields["installPath"] as? String,
                      path.hasPrefix("/"), let tail = tail(path) else { return nil }
                installed.paths.insert(key(path)); installed.paths.insert(key(physicalPath(path)))
                installed.tails.insert(tail)
                installed.plugins.insert(String(tail.split(separator: "/").prefix(2).joined(separator: "/")))
            }
        }
        return installed
    }

    // MARK: - Đánh giá

    static func orphanedAt(_ version: String) -> Date? {
        guard let raw = FileManager.default.contents(atPath: version + "/" + orphanedFile),
              let text = String(data: raw, encoding: .utf8),
              let ms = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)), ms > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }

    /// `.in_use` vắng mặt hoặc trống. Không đọc được thì coi như đang bị khóa.
    static func lockFree(_ directory: String) -> Bool {
        let lock = directory + "/" + lockDirectory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: lock, isDirectory: &isDirectory) else {
            // Không tồn tại; nhưng nếu là symlink hỏng thì vẫn coi là có khóa.
            return (try? FileManager.default.destinationOfSymbolicLink(atPath: lock)) == nil
        }
        guard isDirectory.boolValue, let entries = try? FileManager.default.contentsOfDirectory(atPath: lock) else { return false }
        return entries.isEmpty
    }

    static func realDirectory(_ path: String) -> Bool {
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true && physicalPath(path) == path
    }

    /// Điều kiện chung cho mọi thư mục sắp xóa: không khóa, không ai mở tệp, mọi phiên Claude Code mở sau `since`.
    static func runtimeVerdict(_ path: String, since: Date, probe: Probe) -> Verdict {
        guard lockFree(path) else { return .kept(localized("Một phiên Claude Code đang khóa bản này (.in_use).")) }
        guard let processes = probe.claudeProcesses() else {
            return .kept(localized("Không kiểm tra được các phiên Claude Code đang chạy nên giữ lại."))
        }
        if processes.contains(where: { $0.started <= since }) {
            return .kept(localized("Có phiên Claude Code mở từ trước khi bản này thành bản cũ, có thể vẫn đang dùng. Thoát hẳn Claude Code và Claude Desktop rồi quét lại."))
        }
        switch probe.hasOpenFiles(path) {
        case .some(false): return .deletable
        case .some(true): return .kept(localized("Có tiến trình đang mở tệp trong thư mục này."))
        case .none: return .kept(localized("Không kiểm tra được tệp đang mở (lsof) nên giữ lại."))
        }
    }

    /// Đánh giá một thư mục phiên bản `<cache>/<marketplace>/<plugin>/<version>`.
    public static func verdict(version path: String, home: String, installed: Installed?, probe: Probe) -> Verdict {
        let cache = cacheDirectory(home: home)
        let relative = path.hasPrefix(cache + "/") ? path.dropFirst(cache.count + 1).split(separator: "/") : []
        guard relative.count == 3, realDirectory(path), !relative.contains(where: { $0.hasPrefix(".") }) else {
            return .kept(localized("Đường dẫn không đúng cấu trúc cache plugin."))
        }
        guard let installed else {
            return .kept(localized("Không đọc được installed_plugins.json hoặc định dạng đã thay đổi; Deep Clean không xóa bản nào."))
        }
        if installed.contains(path) { return .kept(localized("Bản đang cài.")) }
        guard installed.plugins.contains(relative.prefix(2).joined(separator: "/").lowercased()) else {
            return .kept(localized("Plugin này không còn bản nào được cài; giữ lại bản cuối để có thể cài lại."))
        }
        guard let orphaned = orphanedAt(path) else {
            return .kept(localized("Claude Code chưa đánh dấu bản này là bản cũ (.orphaned_at)."))
        }
        guard probe.now().timeIntervalSince(orphaned) >= orphanAge else {
            return .kept(localized("Mới thành bản cũ chưa đủ 3 ngày."))
        }
        return runtimeVerdict(path, since: orphaned, probe: probe)
    }

    /// Thư mục clone tạm `<cache>/temp_*` còn sót lại.
    public static func verdict(temp path: String, home: String, probe: Probe) -> Verdict {
        let cache = cacheDirectory(home: home)
        guard (path as NSString).deletingLastPathComponent == cache, (path as NSString).lastPathComponent.hasPrefix(tempPrefix), realDirectory(path) else {
            return .kept(localized("Đường dẫn không đúng cấu trúc cache plugin."))
        }
        guard let modified = newestModification(path) else { return .kept(localized("Không đọc được thời gian sửa đổi.")) }
        guard probe.now().timeIntervalSince(modified) >= tempAge else {
            return .kept(localized("Thư mục tạm mới thay đổi trong 24 giờ qua, có thể đang tải."))
        }
        return runtimeVerdict(path, since: modified, probe: probe)
    }

    /// Thời điểm sửa đổi mới nhất trong cây thư mục (giới hạn số mục để không quét quá lâu).
    static func newestModification(_ path: String) -> Date? {
        let url = URL(fileURLWithPath: path)
        guard var newest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [], errorHandler: { _, _ in false }) else { return nil }
        var count = 0
        for case let child as URL in walker {
            count += 1
            guard count <= 200_000, let date = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
            newest = max(newest, date)
        }
        return newest
    }

    /// Đánh giá lại một mục đã quét, ngay trước khi chạy dọn dẹp.
    public static func revalidate(_ item: ScanItem, home: String, probe: Probe = .system) -> Verdict {
        switch item.ruleID {
        case versionRule: return verdict(version: item.path, home: home, installed: readInstalled(installedFile(home: home)), probe: probe)
        case tempRule: return verdict(temp: item.path, home: home, probe: probe)
        default: return .deletable
        }
    }

    // MARK: - Kiểm tra lại trong script

    /// Điều kiện shell chạy ngay trước `rm`: thất bại thì bỏ qua mục. Không dùng được JSON parser
    /// trong bash nên tìm chuỗi đuôi đường dẫn trong installed_plugins.json — khớp thừa chỉ làm giữ lại thêm.
    static func shellGuard(path: String, installedFile: String?) -> String {
        let p = shellQuote(path)
        var checks: [String] = []
        if let installedFile, let tail = tail(path) {
            let f = shellQuote(installedFile)
            let plain = shellQuote("/" + tail + "\"")
            let escaped = shellQuote("\\/" + tail.replacingOccurrences(of: "/", with: "\\/") + "\"")
            checks.append("[ -r \(f) ] && ! /usr/bin/grep -qiF -e \(plain) -e \(escaped) -- \(f)")
        }
        checks.append("{ [ ! -e \(p)/.in_use ] && [ ! -L \(p)/.in_use ] || { l=$(/bin/ls -A -- \(p)/.in_use) && [ -z \"$l\" ]; }; }")
        checks.append("{ o=$(/usr/sbin/lsof -t -w +D \(p) 2>&1); [ $? -eq 1 ] && [ -z \"$o\" ]; }")
        return checks.joined(separator: " && ")
    }

    // MARK: - Hệ thống

    /// Tiến trình Claude Code: tệp chạy tên `claude` (bản cài gốc, cả bản Claude Desktop nhúng) hoặc
    /// Node chạy gói `@anthropic-ai/claude-code`.
    static func isClaudeCode(_ arguments: String) -> Bool {
        let executable = arguments.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        if (executable as NSString).lastPathComponent == "claude" { return true }
        // Đường dẫn tệp chạy có thể chứa dấu cách ("Application Support"): xét cả "/claude" đứng trước một tham số.
        if arguments.range(of: #"/claude( |$)"#, options: .regularExpression) != nil { return true }
        return arguments.contains("@anthropic-ai/claude-code") || arguments.contains("/claude-code/cli")
    }

    /// Đọc `ps -axww -o pid=,lstart=,args=`; dòng nào không đọc được thì cả kết quả là nil.
    static func parseProcesses(_ output: String) -> [RunningProcess]? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        var result: [RunningProcess] = []
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 7 else {
                if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                return nil
            }
            let arguments = fields.dropFirst(6).joined(separator: " ")
            guard isClaudeCode(arguments) else { continue }
            guard let pid = Int32(fields[0]), let started = formatter.date(from: fields[1...5].joined(separator: " ")) else { return nil }
            result.append(.init(pid: pid, started: started))
        }
        return result
    }

    @Sendable static func systemClaudeProcesses() -> [RunningProcess]? {
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axww", "-o", "pid=,lstart=,args="]
        process.environment = environment
        let pipe = Pipe(), errors = Pipe()
        process.standardOutput = pipe; process.standardError = errors
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        _ = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return parseProcesses(String(decoding: data, as: UTF8.self))
    }

    /// lsof trả 1 cả khi không tìm thấy lẫn khi lỗi; chỉ tin "không có" khi mã 1 và không in gì.
    @Sendable static func systemHasOpenFiles(_ path: String) -> Bool? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/lsof"),
              let result = try? ProcessRunner.run("/usr/sbin/lsof", ["-t", "-w", "+D", path], timeout: 60), !result.timedOut else { return nil }
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.code == 1 && output.isEmpty { return false }
        if result.code == 0 && !output.isEmpty && output.split(separator: "\n").allSatisfy({ Int($0) != nil }) { return true }
        return nil
    }
}

extension Scanner {
    /// Bản plugin cũ của Claude Code. Chỉ bản qua đủ mọi điều kiện của `ClaudePluginCache` mới chọn được;
    /// bản bị giữ lại vẫn hiện kèm lý do để người dùng biết vì sao.
    func collectClaudePlugins() throws {
        try Task.checkCancellation()
        let home = config.home.path
        let cache = ClaudePluginCache.cacheDirectory(home: home)
        guard directory(URL(fileURLWithPath: cache)) else { return }
        let probe = config.claudeProbe
        let installed = ClaudePluginCache.readInstalled(ClaudePluginCache.installedFile(home: home))
        let installedFile = ClaudePluginCache.installedFile(home: home)
        func action(_ path: String, _ verdict: ClaudePluginCache.Verdict, checkInstalled: Bool) -> CleanAction {
            switch verdict {
            case .deletable:
                return .init(kind: .manual, command: "rm -rf -- " + shellQuote(path),
                             guardCheck: ClaudePluginCache.shellGuard(path: path, installedFile: checkInstalled ? installedFile : nil))
            case .kept(let reason):
                return .init(kind: .unavailable, command: reason)
            }
        }
        // Bản bị giữ lại không tính vào "có thể tạo lại".
        func category(_ verdict: ClaudePluginCache.Verdict) -> Category { verdict == .deletable ? .safe : .review }
        for top in subdirs(cache) {
            try Task.checkCancellation()
            let name = top.lastPathComponent
            if name.hasPrefix(ClaudePluginCache.tempPrefix) {
                let verdict = ClaudePluginCache.verdict(temp: top.path, home: home, probe: probe)
                add(.init(ruleID: ClaudePluginCache.tempRule, title: localized("Claude Code — bản tải plugin dở: \(name)"), tool: "claude", path: top.path,
                          scope: .installed, category: category(verdict),
                          impact: localized("Thư mục tạm Claude Code tạo khi tải plugin nhưng không dọn đi. Không phải plugin đang dùng."),
                          clean: action(top.path, verdict, checkInstalled: false)), minimum: mebibyte)
                continue
            }
            for plugin in subdirs(top.path) {
                for version in subdirs(plugin.path) {
                    try Task.checkCancellation()
                    let verdict = ClaudePluginCache.verdict(version: version.path, home: home, installed: installed, probe: probe)
                    if installed?.contains(version.path) == true { continue } // bản đang cài: không liệt kê
                    add(.init(ruleID: ClaudePluginCache.versionRule,
                              title: localized("Claude Code — plugin \(plugin.lastPathComponent) bản cũ \(version.lastPathComponent)"),
                              tool: "claude", path: version.path, scope: .installed, category: category(verdict),
                              impact: localized("Bản plugin cũ (marketplace \(name)) mà Claude Code giữ lại sau khi cập nhật. Bản đang cài không bị đụng tới; Claude Code tải lại được nếu cần."),
                              clean: action(version.path, verdict, checkInstalled: true)), minimum: mebibyte)
                }
            }
        }
    }
}
