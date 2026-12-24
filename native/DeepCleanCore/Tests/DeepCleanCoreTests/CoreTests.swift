import XCTest
@testable import DeepCleanCore

final class CoreTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("deep-clean-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: physicalPath(root.path))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func mkdir(_ suffix: String) throws -> URL {
        let url = root.appendingPathComponent(suffix)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func item(_ path: String, size: Int64 = mebibyte, clean: CleanAction? = nil) -> ScanItem {
        .init(ruleID: "fixture", title: "Fixture", tool: "test", path: path, scope: .project, category: .safe, impact: "Fixture", clean: clean ?? .init(kind: .manual, command: "rm -rf -- " + shellQuote(path)), size: size)
    }
    func testCatalogPreservesAllRulesAndPortableHome() throws {
        let home = root.path + "/O'Brien"
        let catalog = try RuleCatalog.load(home: home)
        XCTAssertEqual(catalog.global.count, 79)
        XCTAssertEqual(catalog.project.count, 47)
        XCTAssertEqual(catalog.global.first?.paths?.first, home + "/.npm/_cacache")
        // "Có thể tạo lại" và "không tạo lại được" không bao giờ đi cùng nhau.
        let permanent = (catalog.global + catalog.project).filter { $0.permanent == true }
        XCTAssertEqual(permanent.count, 9)
        XCTAssertTrue(permanent.allSatisfy { $0.category == .review }, permanent.map(\.id).joined(separator: ", "))
    }
    func testCleanupAllowsUserTmpButNothingElseOutsideHome() throws {
        let home = try mkdir("home").path, tmp = try mkdir("tmp").path
        let leftover = try mkdir("tmp/com.example.App.ShipIt.X1").path
        let plan = try CleanupPlan(items: [item(leftover)], home: home, temporaryDirectory: tmp + "/")
        XCTAssertTrue(plan.content.contains("CLEAN_TMP=" + shellQuote(tmp)))
        for outside in [try mkdir("elsewhere/cache").path, tmp, home] {
            XCTAssertThrowsError(try CleanupPlan(items: [item(outside)], home: home, temporaryDirectory: tmp), outside)
        }
    }
    func testShellQuotingDoesNotInterpretInput() throws {
        for value in ["a b", "O'Brien", "$(touch should-not-exist)", "a\nb"] {
            let result = try ProcessRunner.run("/bin/bash", ["-c", "printf '%s' " + shellQuote(value)], cwd: root.path)
            XCTAssertEqual(result.code, 0); XCTAssertEqual(result.output, value)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("should-not-exist").path))
    }
    func testScannerRequiresMarkersAndSkipsSymlinks() throws {
        let project = try mkdir("project")
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        try Data().write(to: project.appendingPathComponent("pnpm-lock.yaml"))
        let dependencies = try mkdir("project/node_modules")
        try Data(repeating: 1, count: 8192).write(to: dependencies.appendingPathComponent("fixture"))
        _ = try mkdir("unrelated/node_modules")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: project)
        let result = try Scanner(configuration: .init(home: root, roots: [root], includeGlobal: false, minimumBytes: 0)).scan()
        let nodes = result.items.filter { $0.ruleID == "node_modules" }
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes.first?.path, dependencies.path)
        XCTAssertEqual(nodes.first?.category, .safe)
        XCTAssertGreaterThan(nodes.first?.size ?? 0, 0)
    }
    func testProgressReportsRealScopeCountsAndMeasuredBytes() throws {
        let project = try mkdir("project")
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        let build = try mkdir("project/.next")
        try Data(repeating: 1, count: 8192).write(to: build.appendingPathComponent("fixture"))
        let recorder = ProgressRecorder()
        let scanner = try Scanner(configuration: .init(home: root, roots: [root], includeGlobal: false, minimumBytes: 0), onProgress: { recorder.append($0) })
        let result = try scanner.scan()
        let snapshots = recorder.values
        XCTAssertEqual(snapshots.first?.phase, .projects)
        XCTAssertTrue(snapshots.contains { $0.phase == .sizing && $0.fraction == 0 })
        XCTAssertEqual(snapshots.last?.fraction, 1)
        XCTAssertEqual(snapshots.last?.counts[.project], 1)
        XCTAssertEqual(snapshots.last?.counts[.global, default: 0], 0)
        XCTAssertEqual(snapshots.last?.includedScopes, [.project])
        XCTAssertEqual(snapshots.last?.measuredBytes, result.total)
        XCTAssertGreaterThan(snapshots.last?.measuredBytes ?? 0, 0)
    }
    func testUniqueBytesAndPlanDoNotDoubleCountChildren() throws {
        let parent = try mkdir("project/node_modules")
        let child = try mkdir("project/node_modules/nested")
        let items = [item(parent.path, size: 10 * mebibyte), item(child.path, size: 3 * mebibyte)]
        XCTAssertEqual(uniqueBytes(items), 10 * mebibyte)
        let plan = try CleanupPlan(items: items, home: root.path)
        XCTAssertEqual(plan.items.count, 1); XCTAssertEqual(plan.total, 10 * mebibyte)
    }
    func testRejectsOutsideHomeAndSymlinkParents() throws {
        XCTAssertThrowsError(try CleanupPlan(items: [item("/private/tmp/outside")], home: root.path))
        let real = try mkdir("real/cache")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: real.deletingLastPathComponent())
        XCTAssertThrowsError(try CleanupPlan(items: [item(root.path + "/link/cache")], home: root.path))
        XCTAssertThrowsError(try CleanupPlan(items: [item(root.path)], home: root.path))
        XCTAssertThrowsError(try CleanupPlan(items: [item(root.path + "/a/../cache")], home: root.path))
    }
    func testOfficialLocalCommandRunsBeforeRemovingDependencies() throws {
        let project = try mkdir("project")
        let modules = try mkdir("project/node_modules")
        let build = try mkdir("project/build")
        let official = item(build.path, clean: .init(kind: .official, command: "printf test", cwd: project.path))
        let plan = try CleanupPlan(items: [item(modules.path), official], home: root.path)
        XCTAssertEqual(plan.items.first?.path, build.path)
        XCTAssertEqual(try ProcessRunner.run("/bin/bash", ["-n", "-c", plan.content]).code, 0)
    }
    func testCleanupOnlyDeletesExplicitTemporaryFixture() throws {
        let target = try mkdir("to-remove/cache")
        let retained = try mkdir("retained")
        try Data("keep".utf8).write(to: retained.appendingPathComponent("important"))
        let plan = try CleanupPlan(items: [item(target.path)], home: root.path)
        let result = try plan.run(in: root.appendingPathComponent("scripts"), onOutput: { _ in })
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.appendingPathComponent("important").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("scripts").path).filter { $0.hasSuffix(".log") }.count, 1)
    }
    /// Ổ đầy: không ghi được script lẫn nhật ký thì vẫn phải dọn được.
    func testCleanupRunsWhenScriptsDirectoryIsNotWritable() throws {
        let target = try mkdir("full-disk/cache")
        let locked = try mkdir("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let plan = try CleanupPlan(items: [item(target.path)], home: root.path)
        let result = try plan.run(in: locked.appendingPathComponent("scripts"), onOutput: { _ in })
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: locked.appendingPathComponent("scripts").path))
    }
    func testRejectsSymlinkSwapAfterPreparingPlan() throws {
        let target = try mkdir("cache")
        let retained = try mkdir("important")
        let plan = try CleanupPlan(items: [item(target.path)], home: root.path)
        try FileManager.default.removeItem(at: target)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: retained)
        XCTAssertThrowsError(try plan.run(in: root.appendingPathComponent("scripts"), onOutput: { _ in }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
    }
    func testHistoryPersistsComparisonAndKeepsThirtyScans() throws {
        let store = HistoryStore(directory: root.appendingPathComponent("data"))
        _ = try store.record(.init(items: [item(root.path + "/cache", size: mebibyte)]))
        let latest = try store.record(.init(items: [item(root.path + "/cache", size: 3 * mebibyte), item(root.path + "/new")])).last!
        XCTAssertEqual(latest.items[0].delta, 2 * mebibyte)
        XCTAssertTrue(latest.items[1].isNew)
        for _ in 0..<32 { _ = try store.record(.init(items: [])) }
        XCTAssertEqual(try store.load().count, 30)
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [ScanProgress] = []
    func append(_ progress: ScanProgress) {
        lock.lock(); defer { lock.unlock() }
        snapshots.append(progress)
    }
    var values: [ScanProgress] {
        lock.lock(); defer { lock.unlock() }
        return snapshots
    }
}
