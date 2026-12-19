import XCTest
@testable import DeepCleanCore

final class ClaudePluginTests: XCTestCase {
    var home: String!
    var cache: String { home + "/.claude/plugins/cache" }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        let root = "/private/tmp/deep-clean-claude-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        home = physicalPath(root)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: home) }

    func probe(processes: [ClaudePluginCache.RunningProcess]? = [], openFiles: Bool? = false) -> ClaudePluginCache.Probe {
        let now = self.now
        return .init(claudeProcesses: { processes }, hasOpenFiles: { _ in openFiles }, now: { now })
    }
    @discardableResult
    func version(_ relative: String, orphanedDaysAgo: Double? = nil, lock: Bool = false) throws -> String {
        let path = cache + "/" + relative
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4096).write(to: URL(fileURLWithPath: path + "/plugin.json"))
        if let orphanedDaysAgo {
            let ms = Int64((now.timeIntervalSince1970 - orphanedDaysAgo * day) * 1000)
            try Data(String(ms).utf8).write(to: URL(fileURLWithPath: path + "/.orphaned_at"))
        }
        if lock {
            try FileManager.default.createDirectory(atPath: path + "/.in_use", withIntermediateDirectories: true)
            try Data("{\"pid\":1}".utf8).write(to: URL(fileURLWithPath: path + "/.in_use/1"))
        }
        return path
    }
    func writeInstalled(_ paths: [String: String]) throws {
        var plugins: [String: Any] = [:]
        for (id, path) in paths { plugins[id] = [["scope": "user", "installPath": path, "version": (path as NSString).lastPathComponent]] }
        try writeInstalledRaw(JSONSerialization.data(withJSONObject: ["version": 2, "plugins": plugins]))
    }
    func writeInstalledRaw(_ data: Data) throws {
        try data.write(to: URL(fileURLWithPath: ClaudePluginCache.installedFile(home: home)))
    }
    func verdict(_ path: String, probe: ClaudePluginCache.Probe? = nil) -> ClaudePluginCache.Verdict {
        ClaudePluginCache.verdict(version: path, home: home, installed: ClaudePluginCache.readInstalled(ClaudePluginCache.installedFile(home: home)), probe: probe ?? self.probe())
    }

    func testOnlyOldOrphanedUnlockedVersionsAreDeletable() throws {
        let current = try version("mkt/tools/2.0.0")
        let old = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        let fresh = try version("mkt/tools/1.5.0", orphanedDaysAgo: 1)
        let unmarked = try version("mkt/tools/0.9.0")
        let locked = try version("mkt/tools/0.8.0", orphanedDaysAgo: 30, lock: true)
        try writeInstalled(["tools@mkt": current])

        XCTAssertEqual(verdict(old), .deletable)
        XCTAssertNotNil(verdict(current).reason)
        XCTAssertNotNil(verdict(fresh).reason, "chưa đủ 3 ngày")
        XCTAssertNotNil(verdict(unmarked).reason, "chưa có .orphaned_at")
        XCTAssertNotNil(verdict(locked).reason, ".in_use có khóa")
    }

    func testRunningSessionsAndUnknownStateKeepVersions() throws {
        let current = try version("mkt/tools/2.0.0")
        let old = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        try writeInstalled(["tools@mkt": current])
        let before = ClaudePluginCache.RunningProcess(pid: 42, started: now - 20 * day)
        let after = ClaudePluginCache.RunningProcess(pid: 43, started: now - day)
        XCTAssertNotNil(verdict(old, probe: probe(processes: [before])).reason, "phiên mở trước khi bản thành cũ")
        XCTAssertEqual(verdict(old, probe: probe(processes: [after])), .deletable)
        XCTAssertNotNil(verdict(old, probe: probe(processes: nil)).reason, "không đọc được danh sách tiến trình")
        XCTAssertNotNil(verdict(old, probe: probe(openFiles: true)).reason)
        XCTAssertNotNil(verdict(old, probe: probe(openFiles: nil)).reason, "lsof không trả lời được")
    }

    func testUnreadableOrUnknownInstalledFileDeletesNothing() throws {
        let current = try version("mkt/tools/2.0.0")
        let old = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        for raw in ["", "{", #"{"version":3,"plugins":{}}"#, #"{"version":2}"#, #"{"plugins":{}}"#,
                    #"{"version":2,"plugins":{"tools@mkt":{"installPath":"x"}}}"#,
                    #"{"version":2,"plugins":{"tools@mkt":[{"path":"\#(current)"}]}}"#] {
            try writeInstalledRaw(Data(raw.utf8))
            XCTAssertNotNil(verdict(old).reason, raw)
        }
        try FileManager.default.removeItem(atPath: ClaudePluginCache.installedFile(home: home))
        XCTAssertNotNil(verdict(old).reason, "thiếu tệp")
    }

    func testInstalledPathMatchesAcrossCaseAndPrefix() throws {
        let installedOld = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        _ = try version("mkt/tools/2.0.0", orphanedDaysAgo: 10)
        // Bản ghi dùng chữ hoa và tiền tố khác (CLAUDE_CONFIG_DIR/symlink): vẫn phải nhận ra là bản đang cài.
        try writeInstalled(["tools@mkt": "/Volumes/Other/.claude/plugins/cache/MKT/Tools/1.0.0"])
        XCTAssertEqual(verdict(installedOld).reason, "Bản đang cài.")
    }

    func testUninstalledPluginKeepsEveryVersion() throws {
        let current = try version("mkt/tools/2.0.0")
        let other = try version("mkt/gone/1.0.0", orphanedDaysAgo: 30)
        try writeInstalled(["tools@mkt": current])
        XCTAssertNotNil(verdict(other).reason)
    }

    func testPathsOutsideCacheLayoutAreRejected() throws {
        let current = try version("mkt/tools/2.0.0")
        try writeInstalled(["tools@mkt": current])
        let deeper = try version("mkt/tools/1.0.0/nested", orphanedDaysAgo: 10)
        XCTAssertNotNil(verdict(deeper).reason)
        let target = try version("mkt/tools/0.1.0", orphanedDaysAgo: 10)
        let link = cache + "/mkt/tools/0.2.0"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        XCTAssertNotNil(verdict(link).reason, "symlink")
    }

    func testTempClonesNeedAgeAndNoUse() throws {
        let temp = cache + "/temp_subdir_1_abc"
        try FileManager.default.createDirectory(atPath: temp, withIntermediateDirectories: true)
        // Thư mục vừa tạo: theo đồng hồ thật thì mới, phải giữ.
        XCTAssertNotNil(ClaudePluginCache.verdict(temp: temp, home: home, probe: .init(claudeProcesses: { [] }, hasOpenFiles: { _ in false })).reason)
        let later = Date() + 2 * day
        XCTAssertEqual(ClaudePluginCache.verdict(temp: temp, home: home, probe: .init(claudeProcesses: { [] }, hasOpenFiles: { _ in false }, now: { later })), .deletable)
    }

    func testScannerListsOldVersionsButNotInstalledOne() throws {
        let current = try version("mkt/tools/2.0.0")
        let old = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        let locked = try version("mkt/tools/0.8.0", orphanedDaysAgo: 30, lock: true)
        try writeInstalled(["tools@mkt": current])
        let scanner = try Scanner(configuration: .init(home: URL(fileURLWithPath: home), claudeProbe: probe()))
        try scanner.collectClaudePlugins()
        let items = Dictionary(uniqueKeysWithValues: scanner.candidates.values.map { ($0.path, $0) })
        XCTAssertNil(items[current])
        XCTAssertEqual(items[old]?.clean.kind, .manual)
        XCTAssertEqual(items[old]?.category, .safe)
        XCTAssertNotNil(items[old]?.clean.guardCheck)
        XCTAssertEqual(items[locked]?.clean.kind, .unavailable)
        XCTAssertEqual(items[locked]?.category, .review)
        XCTAssertFalse(items[locked]?.selectable ?? true)
    }

    func testScriptRechecksBeforeDeleting() throws {
        let current = try version("mkt/tools/2.0.0")
        let old = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        let other = try version("mkt/tools/0.9.0", orphanedDaysAgo: 10)
        try writeInstalled(["tools@mkt": current])
        let scanner = try Scanner(configuration: .init(home: URL(fileURLWithPath: home), claudeProbe: probe()))
        try scanner.collectClaudePlugins()
        let items = scanner.candidates.values.filter { [old, other].contains($0.path) }
        XCTAssertEqual(items.count, 2)
        let plan = try CleanupPlan(items: Array(items), home: home, temporaryDirectory: home + "/tmp")
        // Sau khi quét: bản 0.9.0 bị khóa bởi một phiên mới. Script phải bỏ qua nó.
        try FileManager.default.createDirectory(atPath: other + "/.in_use", withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: other + "/.in_use/99"))
        let script = try plan.save(to: URL(fileURLWithPath: home + "/scripts"))
        let result = try ProcessRunner.run("/bin/bash", [script.path], cwd: home)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old), result.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other), result.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: current))
    }

    func testScriptSkipsVersionThatBecameInstalled() throws {
        let current = try version("mkt/tools/2.0.0")
        let old = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        try writeInstalled(["tools@mkt": current])
        let scanner = try Scanner(configuration: .init(home: URL(fileURLWithPath: home), claudeProbe: probe()))
        try scanner.collectClaudePlugins()
        let plan = try CleanupPlan(items: Array(scanner.candidates.values), home: home, temporaryDirectory: home + "/tmp")
        try writeInstalled(["tools@mkt": old]) // người dùng hạ về 1.0.0 sau khi quét
        let script = try plan.save(to: URL(fileURLWithPath: home + "/scripts"))
        let result = try ProcessRunner.run("/bin/bash", [script.path], cwd: home)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old), result.output)
        // Và chạy qua app thì dừng hẳn trước khi chạy script.
        XCTAssertThrowsError(try plan.run(in: URL(fileURLWithPath: home + "/scripts"), claudeProbe: probe()) { _ in })
        XCTAssertTrue(FileManager.default.fileExists(atPath: old))
    }

    func testRunDeletesWhenStillSafe() throws {
        let current = try version("mkt/tools/2.0.0")
        let old = try version("mkt/tools/1.0.0", orphanedDaysAgo: 10)
        try writeInstalled(["tools@mkt": current])
        let scanner = try Scanner(configuration: .init(home: URL(fileURLWithPath: home), claudeProbe: probe()))
        try scanner.collectClaudePlugins()
        let plan = try CleanupPlan(items: Array(scanner.candidates.values), home: home, temporaryDirectory: home + "/tmp")
        let result = try plan.run(in: URL(fileURLWithPath: home + "/scripts"), claudeProbe: probe()) { _ in }
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old))
        XCTAssertTrue(FileManager.default.fileExists(atPath: current))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache + "/mkt/tools"))
    }

    func testProcessParsing() {
        let output = """
          501 Sat Dec 19 09:34:38 2026     /Applications/Claude.app/Contents/MacOS/Claude
          502 Sat Dec  5 09:34:51 2026     /Users/a/Library/Application Support/Claude/claude-code/claude.app/Contents/MacOS/claude --print
          503 Sat Dec 19 10:00:00 2026     /Users/a/.local/bin/claude
          504 Sat Dec 19 10:00:00 2026     node /opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js
          505 Sat Dec 19 10:00:00 2026     /usr/bin/vim notes.txt
        """
        XCTAssertEqual(ClaudePluginCache.parseProcesses(output)?.map(\.pid), [502, 503, 504])
        XCTAssertNil(ClaudePluginCache.parseProcesses("  503 garbage /x/claude\n"))
    }
}
