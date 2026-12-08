import XCTest
@testable import DeepCleanCore

final class ApplicationTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/private/tmp/deep-clean-app-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: physicalPath(root.path))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    @discardableResult func directory(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func app(_ name: String, id: String = "org.example.Editor") throws -> String {
        let contents = try directory("Applications/" + name + ".app/Contents")
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": "1.2"], format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return contents.deletingLastPathComponent().path
    }
    func inventory() throws -> [InstalledApplication] {
        try ApplicationInventory.scan(roots: [root.path + "/Applications"], home: root.path).applications
    }
    func testInventoryDoesNotListEmbeddedHelpersAndProtectsSelfAndLinks() throws {
        let path = try app("Editor")
        _ = try directory("Applications/Editor.app/Contents/Helpers/Helper.app")
        _ = try app("Deep Clean", id: "dev.deepclean.macos")
        try FileManager.default.createSymbolicLink(atPath: root.path + "/Applications/Alias.app", withDestinationPath: path)
        let apps = try inventory()
        XCTAssertEqual(apps.count, 3)
        XCTAssertTrue(try XCTUnwrap(apps.first { $0.name == "Editor" && $0.path == path }).removable)
        XCTAssertFalse(try XCTUnwrap(apps.first { $0.name == "Deep Clean" }).removable)
        XCTAssertFalse(try XCTUnwrap(apps.first { $0.path.hasSuffix("Alias.app") }).removable)
        XCTAssertThrowsError(try UninstallPlan.prepare(applications: apps, allApplications: apps, home: root.path))
    }
    func testPlanMatchesExactIDAndRequiresReviewForNameOnlyData() throws {
        _ = try app("Editor")
        let exact = try directory("Library/Caches/org.example.Editor").path
        let review = try directory("Library/Application Support/Editor").path
        let unrelated = try directory("Library/Caches/org.example.EditorOther").path
        let shared = try directory("Library/Group Containers/org.example.Editor").path
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps, allApplications: apps, home: root.path)
        XCTAssertTrue(try XCTUnwrap(plan.artifacts.first { $0.path == exact }).selectedByDefault)
        XCTAssertFalse(try XCTUnwrap(plan.artifacts.first { $0.path == review }).selectedByDefault)
        XCTAssertFalse(plan.artifacts.contains { $0.path == unrelated || $0.path == shared })
        let selected = Set(plan.artifacts.filter(\.selectedByDefault).map(\.id))
        XCTAssertEqual(try plan.validatedTargets(selected: selected, currentApplications: apps).count, 2)
        XCTAssertThrowsError(try plan.validatedTargets(selected: [exact], currentApplications: apps))
        XCTAssertThrowsError(try plan.validatedTargets(selected: selected.union([shared]), currentApplications: apps))
    }
    func testPreservesDataWhenAnotherCopyRemainsOrAppears() throws {
        let first = try app("Editor")
        _ = try directory("Library/Caches/org.example.Editor")
        let initial = try inventory()
        let plan = try UninstallPlan.prepare(applications: initial, allApplications: initial, home: root.path)
        _ = try app("Editor Copy")
        let apps = try inventory()
        let chosen = apps.filter { $0.path == first }
        let safePlan = try UninstallPlan.prepare(applications: chosen, allApplications: apps, home: root.path)
        XCTAssertEqual(safePlan.artifacts.count, 1)
        XCTAssertFalse(safePlan.skipped.isEmpty)
        XCTAssertThrowsError(try plan.validatedTargets(selected: Set(plan.artifacts.map(\.id)), currentApplications: apps))
    }
    func testRejectsSymlinkSwapAndChangedBundleAfterReview() throws {
        let path = try app("Editor")
        let cache = try directory("Library/Caches/org.example.Editor")
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps, allApplications: apps, home: root.path)
        let selected = Set(plan.artifacts.map(\.id))
        try FileManager.default.moveItem(at: cache, to: root.appendingPathComponent("retained"))
        try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: root.appendingPathComponent("retained"))
        XCTAssertThrowsError(try plan.validatedTargets(selected: selected, currentApplications: apps))
        _ = try app("Editor", id: "org.other.App")
        XCTAssertThrowsError(try plan.validatedTargets(selected: [path], currentApplications: inventory()))
    }
    func testMalformedBundleIDCannotEscapeLibrary() throws {
        _ = try app("Editor", id: "org.example/../../Documents")
        _ = try directory("Library/Caches/org.example")
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps, allApplications: apps, home: root.path)
        XCTAssertEqual(plan.artifacts.count, 1)
        XCTAssertFalse(UninstallPlan.validBundleID("org..example"))
        XCTAssertFalse(UninstallPlan.validBundleID("org.example/evil"))
    }
    func testBundleSizeMeasuresPayloadAndDoesNotReportMissingOrLinkedAppsAsZero() throws {
        let path = try app("Editor")
        let payload = Data(repeating: 123, count: 128 * 1024)
        try payload.write(to: URL(fileURLWithPath: path + "/Contents/Payload"))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(ApplicationInventory.bundleBytes(at: path)), Int64(payload.count))
        XCTAssertNil(ApplicationInventory.bundleBytes(at: root.path + "/Applications/Missing.app"))
        let alias = root.path + "/Applications/Alias.app"
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: path)
        XCTAssertNil(ApplicationInventory.bundleBytes(at: alias))
    }
    func bundle(_ path: String, id: String, executable: String) throws {
        let contents = try directory(path + "/Contents")
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": executable], format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }
    func file(_ path: String) throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url.path
    }
    /// Mirrors Folx: a helper with its own bundle ID, a Safari extension nested under the
    /// app's ID, a crash report named after the executable and a plug-in link into its data.
    func testPlanFindsHelperExtensionCrashReportAndPlugInLeftovers() throws {
        let path = try app("Folx", id: "com.eltima.Folx3")
        try bundle("Applications/Folx.app/Contents/Resources/FolxAgent.app", id: "com.eltima.FolxAgent", executable: "FolxAgent")
        try bundle("Applications/Folx.app/Contents/PlugIns/Ext.appex", id: "com.eltima.Folx3.FolxSafariExtension", executable: "Ext")
        try bundle("Applications/Folx.app/Contents/Frameworks/Sparkle.framework/XPCServices/Downloader.xpc", id: "org.sparkle-project.Downloader", executable: "Downloader")
        let info = root.path + "/Applications/Folx.app/Contents/Info.plist"
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.eltima.Folx3", "CFBundleName": "Folx", "CFBundleExecutable": "Folx"], format: .xml, options: 0)
        try plist.write(to: URL(fileURLWithPath: info))
        let helperPrefs = try file("Library/Preferences/com.eltima.FolxAgent.plist")
        let scripts = try directory("Library/Application Scripts/com.eltima.Folx3.FolxSafariExtension").path
        let crash = try file("Library/Application Support/CrashReporter/Folx_2DF0976A-FA5E-5A17-AAA9-01F2D3EEA2BB.plist")
        let report = try file("Library/Logs/DiagnosticReports/Folx-2026-01-02-030405.ips")
        let link = root.path + "/Library/Internet Plug-Ins/Folx3Plugin.plugin"
        _ = try directory("Library/Internet Plug-Ins")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: root.path + "/Library/Application Support/Folx/Folx3Plugin.plugin")
        // Not Folx's: another app's crash report, a shared framework's data, a sibling ID.
        let other = try file("Library/Application Support/CrashReporter/Folxy_2DF0976A-FA5E-5A17-AAA9-01F2D3EEA2BB.plist")
        let sparkle = try directory("Library/Caches/org.sparkle-project.Downloader").path
        let sibling = try directory("Library/Caches/com.eltima.Folx3Pro").path
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps, allApplications: apps, home: root.path)
        for expected in [helperPrefs, scripts, crash, report, link] {
            XCTAssertTrue(try XCTUnwrap(plan.artifacts.first { $0.path == expected }, expected).selectedByDefault, expected)
        }
        XCTAssertFalse(plan.artifacts.contains { [other, sparkle, sibling].contains($0.path) })
        let selected = Set(plan.artifacts.filter(\.selectedByDefault).map(\.id))
        XCTAssertEqual(try plan.validatedTargets(selected: selected, currentApplications: apps).count, 6)
        XCTAssertTrue(selected.contains(path))
    }
    func testKeepsNestedDataOfAnotherInstalledApp() throws {
        _ = try app("Editor")
        _ = try app("Editor Pro", id: "org.example.Editor.Pro")
        let pro = try directory("Library/Caches/org.example.Editor.Pro").path
        let ext = try directory("Library/Containers/org.example.Editor.Share").path
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps.filter { $0.name == "Editor" }, allApplications: apps, home: root.path)
        XCTAssertFalse(plan.artifacts.contains { $0.path == pro })
        XCTAssertTrue(plan.artifacts.contains { $0.path == ext })
    }
}
