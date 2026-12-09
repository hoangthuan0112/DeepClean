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
    func testAcceptsRewrittenPreferencesAndSkipsRecreatedFolders() throws {
        let path = try app("Editor")
        let prefs = root.appendingPathComponent("Library/Preferences/org.example.Editor.plist")
        _ = try directory("Library/Preferences")
        try write(["a": 1], to: "Library/Preferences/org.example.Editor.plist")
        let cache = try directory("Library/Caches/org.example.Editor")
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps, allApplications: apps, home: root.path)
        let selected = Set(plan.artifacts.map(\.id))
        // cfprefsd lưu thiết lập bằng cách thay tệp: inode mới, cùng đường dẫn.
        try FileManager.default.removeItem(at: prefs)
        _ = try directory("Library/Preferences/filler")
        try write(["a": 2], to: "Library/Preferences/org.example.Editor.plist")
        XCTAssertEqual(Set(try plan.validatedTargets(selected: selected, currentApplications: apps).map(\.path)), [path, prefs.path, cache.path])
        // Thư mục bị tạo lại thì bỏ qua, không dừng cả lần gỡ.
        try FileManager.default.moveItem(at: cache, to: root.appendingPathComponent("old-cache"))
        _ = try directory("Library/Caches/org.example.Editor")
        XCTAssertEqual(Set(try plan.validatedTargets(selected: selected, currentApplications: apps).map(\.path)), [path, prefs.path])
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
    func write(_ plist: [String: Any], to path: String) throws {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: root.appendingPathComponent(path))
    }
    func testFindsLaunchAgentsAndOnlyTrustsThoseTiedToTheApp() throws {
        let path = try app("Editor")
        _ = try app("Other", id: "org.example.Other")
        _ = try directory("Library/LaunchAgents")
        _ = try directory("Library/Application Support/Editor")
        try write(["Label": "org.example.Editor.updater", "ProgramArguments": [path + "/Contents/MacOS/updater", "--check"]], to: "Library/LaunchAgents/org.example.Editor.updater.plist")
        try write(["Label": "org.vendor.cleanup", "Program": root.path + "/Library/Application Support/Editor/cleanup"], to: "Library/LaunchAgents/org.vendor.cleanup.plist")
        try write(["Label": "org.example.Other.agent", "Program": "/usr/bin/true"], to: "Library/LaunchAgents/org.example.Other.agent.plist")
        // Carries the app's ID but runs a shared program that stays on disk.
        try write(["Label": "org.example.Editor.shared", "Program": "/usr/bin/true"], to: "Library/LaunchAgents/org.example.Editor.shared.plist")
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps.filter { $0.name == "Editor" }, allApplications: apps, home: root.path)
        let agents = root.path + "/Library/LaunchAgents/"
        let exact = try XCTUnwrap(plan.artifacts.first { $0.path == agents + "org.example.Editor.updater.plist" })
        XCTAssertEqual(exact.kind, .exactData)
        XCTAssertEqual(plan.launchAgentLabel(exact), "org.example.Editor.updater")
        XCTAssertEqual(plan.artifacts.first { $0.path == agents + "org.vendor.cleanup.plist" }?.kind, .reviewData)
        XCTAssertEqual(plan.artifacts.first { $0.path == agents + "org.example.Editor.shared.plist" }?.kind, .reviewData)
        XCTAssertFalse(plan.artifacts.contains { $0.path == agents + "org.example.Other.agent.plist" })
        XCTAssertNil(plan.launchAgentLabel(try XCTUnwrap(plan.artifacts.first { $0.kind == .application })))
    }
    func testGroupContainersComeFromTheSignatureAndStayWhenShared() throws {
        let path = try app("Editor")
        let other = try app("Other", id: "org.example.Other")
        let own = try directory("Library/Group Containers/TEAM123456.org.example.editor").path
        let shared = try directory("Library/Group Containers/TEAM123456.suite").path
        let undeclared = try directory("Library/Group Containers/TEAM123456.else").path
        let groups: (String) -> [String] = { $0 == path ? ["TEAM123456.org.example.editor", "TEAM123456.suite", "../escape", "TEAM123456.missing"] : $0 == other ? ["TEAM123456.suite"] : [] }
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps.filter { $0.name == "Editor" }, allApplications: apps, home: root.path, groups: groups)
        XCTAssertEqual(plan.artifacts.first { $0.path == own }?.kind, .exactData)
        XCTAssertEqual(plan.artifacts.first { $0.path == shared }?.kind, .sharedData)
        XCTAssertFalse(plan.artifacts.contains { $0.path == undeclared || $0.path.contains("escape") })
        XCTAssertThrowsError(try UninstallPlan.validatePath(own + "/Library", kind: .exactData, home: root.path))
        // Once the other app is selected too, nothing keeps the suite group.
        let both = try UninstallPlan.prepare(applications: apps, allApplications: apps, home: root.path, groups: groups)
        XCTAssertEqual(both.artifacts.first { $0.path == shared }?.kind, .exactData)
    }
    func testFindsPerUserSystemFoldersByBundleIDOnly() throws {
        _ = try app("Editor")
        _ = try app("Other", id: "org.example.Editor.other")
        let temp = try directory("var/T").path
        let cache = try directory("var/C/org.example.Editor").path
        let helper = try directory("var/T/org.example.Editor.helper").path
        let clone = try directory("var/X/org.example.Editor.code_sign_clone").path
        let kept = try directory("var/C/org.example.Editor.other").path
        let unrelated = try directory("var/C/org.example.EditorX").path
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps.filter { $0.name == "Editor" }, allApplications: apps, home: root.path, temporaryDirectory: temp + "/")
        for path in [cache, helper, clone] { XCTAssertEqual(plan.artifacts.first { $0.path == path }?.kind, .exactData, path) }
        XCTAssertFalse(plan.artifacts.contains { $0.path == kept || $0.path == unrelated })
        let selected = Set(plan.artifacts.filter(\.selectedByDefault).map(\.id))
        XCTAssertEqual(try plan.validatedTargets(selected: selected, currentApplications: apps).count, 4)
        XCTAssertThrowsError(try UninstallPlan.validatePath(cache, kind: .exactData, home: root.path))
        XCTAssertThrowsError(try UninstallPlan.validatePath(cache + "/inner", kind: .exactData, home: root.path, userRoots: plan.userRoots))
    }
    func testHomeToolFoldersNeedReviewAndProtectedNamesAreNeverOffered() throws {
        _ = try app("Editor Pro")
        _ = try app("SSH", id: "org.example.ssh")
        _ = try app("Keeper", id: "org.example.keeper")
        let dot = try directory(".editor-pro").path
        let config = try directory(".config/editorpro").path
        _ = try directory(".ssh"); _ = try directory(".keeper"); _ = try directory("Documents/editor-pro")
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps.filter { $0.name != "Keeper" }, allApplications: apps, home: root.path)
        XCTAssertEqual(plan.artifacts.first { $0.path == dot }?.kind, .reviewData)
        XCTAssertEqual(plan.artifacts.first { $0.path == config }?.kind, .reviewData)
        XCTAssertFalse(plan.artifacts.contains { $0.path.hasSuffix("/.ssh") || $0.path.hasSuffix("/.keeper") || $0.path.contains("Documents") })
        for path in [root.path + "/.ssh", root.path + "/Documents", root.path + "/.config", root.path + "/Documents/editor-pro"] {
            XCTAssertThrowsError(try UninstallPlan.validatePath(path, kind: .reviewData, home: root.path), path)
        }
    }
    func testReadsAppGroupsFromARealSignature() {
        // Unsigned or missing bundles declare nothing; a signed system app must not crash the parser.
        XCTAssertEqual(UninstallPlan.applicationGroups(root.path + "/Missing.app"), [])
        _ = UninstallPlan.applicationGroups("/System/Applications/Calculator.app")
    }
    func testCatalogAddsVendorNamedDataForReviewAndNeverWholeStandardFolders() throws {
        _ = try app("Chat", id: "org.example.chat")
        _ = try app("Other", id: "org.example.other")
        let data = try directory("Library/Application Support/ChatData").path
        let shared = try directory("Library/Application Support/VendorShared").path
        let pref = root.path + "/Library/Preferences/org.example.chat.extra.plist"
        _ = try directory("Library/Preferences"); try write(["a": 1], to: "Library/Preferences/org.example.chat.extra.plist")
        _ = try directory("Library/Caches/keep"); _ = try directory("Documents/ChatFiles")
        let catalog = CaskCatalog(entries: [
            .init(apps: ["Chat.app"], bundleIDs: ["org.example.chat"], paths: ["~/Library/Application Support/ChatData", "~/Library/Application Support/VendorShared",
                  "~/Library/Preferences/org.example.chat.*.plist", "~/Library/Caches", "~/Documents/ChatFiles", "~/Library/Application Support/../../escape"]),
            .init(apps: ["Other.app"], bundleIDs: ["org.example.other"], paths: ["~/Library/Application Support/VendorShared"]),
            .init(apps: ["Chat.app"], bundleIDs: ["com.someone.else"], paths: ["~/Library/Caches/keep"])
        ])
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps.filter { $0.name == "Chat" }, allApplications: apps, home: root.path, catalog: catalog, systemRoot: root.path + "/sys")
        XCTAssertEqual(plan.artifacts.first { $0.path == data }?.kind, .reviewData)
        XCTAssertEqual(plan.artifacts.first { $0.path == shared }?.kind, .sharedData)
        XCTAssertEqual(plan.artifacts.first { $0.path == pref }?.kind, .exactData)
        XCTAssertFalse(plan.artifacts.contains { $0.path.hasSuffix("/Library/Caches") || $0.path.contains("Documents") || $0.path.hasSuffix("/keep") })
        // Same app name, different bundle ID: the other entry is not used.
        XCTAssertNil(catalog.entry(appFile: "Chat.app", bundleID: "net.unrelated.chat"))
        XCTAssertNotNil(CaskCatalog.shared.entry(appFile: "Zalo.app", bundleID: "com.vng.zalo"))
    }
    func testSystemLeftoversNeedExactEvidenceAndGoThroughTheAdminScript() throws {
        let path = try app("Editor")
        _ = try app("Other", id: "org.example.Other")
        let sys = root.path + "/sys"
        for folder in ["Library/LaunchDaemons", "Library/LaunchAgents", "Library/PrivilegedHelperTools", "Library/Application Support/org.example.Editor",
                       "Library/Application Support/Editor", "usr/local/bin", "private/var/db/receipts"] { _ = try directory("sys/" + folder) }
        let helper = sys + "/Library/PrivilegedHelperTools/org.example.Editor.helper"
        FileManager.default.createFile(atPath: helper, contents: Data())
        FileManager.default.createFile(atPath: sys + "/Library/PrivilegedHelperTools/org.example.Other.helper", contents: Data())
        try write(["Label": "org.example.Editor.daemon", "Program": helper], to: "sys/Library/LaunchDaemons/org.example.Editor.daemon.plist")
        try write(["Label": "org.example.Other.daemon", "Program": "/usr/bin/true"], to: "sys/Library/LaunchDaemons/org.example.Other.daemon.plist")
        try write(["PackageIdentifier": "org.example.Editor"], to: "sys/private/var/db/receipts/org.example.Editor.plist")
        try write(["PackageIdentifier": "org.example.pkg.EditorCore"], to: "sys/private/var/db/receipts/org.example.pkg.EditorCore.plist")
        try write(["PackageIdentifier": "org.example.Other"], to: "sys/private/var/db/receipts/org.example.Other.plist")
        try FileManager.default.createSymbolicLink(atPath: sys + "/usr/local/bin/editor", withDestinationPath: path + "/Contents/MacOS/editor")
        try FileManager.default.createSymbolicLink(atPath: sys + "/usr/local/bin/other", withDestinationPath: "/usr/bin/true")
        let catalog = CaskCatalog(entries: [.init(apps: ["Editor.app"], bundleIDs: ["org.example.Editor"], packages: ["org.example.pkg.*"])])
        let apps = try inventory()
        let plan = try UninstallPlan.prepare(applications: apps.filter { $0.name == "Editor" }, allApplications: apps, home: root.path, catalog: catalog, systemRoot: sys)
        let system = plan.artifacts.filter(\.system).map { String($0.path.dropFirst(sys.count)) }.sorted()
        XCTAssertEqual(system, ["/Library/Application Support/org.example.Editor", "/Library/LaunchDaemons/org.example.Editor.daemon.plist",
                                "/Library/PrivilegedHelperTools/org.example.Editor.helper", "/private/var/db/receipts/org.example.Editor.plist",
                                "/private/var/db/receipts/org.example.pkg.EditorCore.plist", "/usr/local/bin/editor"])
        XCTAssertTrue(plan.artifacts.filter(\.system).allSatisfy { $0.kind == .exactData && !$0.needsAdmin })
        // Writable scratch folders need no password; the script itself is checked with forced targets.
        var forced = plan.artifacts.filter(\.system)
        for index in forced.indices { forced[index].needsAdmin = true }
        let script = try plan.adminScript(forced)
        XCTAssertTrue(script.contains("launchctl bootout 'system/org.example.Editor.daemon'"))
        XCTAssertTrue(script.contains("pkgutil --forget 'org.example.pkg.EditorCore'"))
        XCTAssertTrue(script.contains("sys_rm " + shellQuote(helper)))
        XCTAssertFalse(script.contains("Other"))
        // The script only deletes inside the allowed folders, and removes a link as a link.
        let result = try ProcessRunner.run("/bin/bash", ["-c", script.replacingOccurrences(of: "/usr/sbin/pkgutil", with: "/usr/bin/true").replacingOccurrences(of: "/bin/launchctl", with: "/usr/bin/true")])
        XCTAssertTrue(result.output.contains("SUMMARY 6 0"), result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: helper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/Contents/Info.plist"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sys + "/Library/PrivilegedHelperTools/org.example.Other.helper"))
        // Anything outside the allowed folders is refused before a script exists.
        var stray = forced[0]; stray = UninstallArtifact(path: root.path + "/Library", title: "", kind: .exactData, owners: [], size: nil, note: "", fileNumber: 0, deviceNumber: 0, system: true, needsAdmin: true)
        XCTAssertThrowsError(try plan.adminScript([stray]))
        XCTAssertThrowsError(try UninstallPlan.validatePath(sys + "/Library/LaunchDaemons", kind: .exactData, home: root.path, systemRoot: sys))
        XCTAssertThrowsError(try UninstallPlan.validatePath(sys + "/usr/local/bin/../bin/editor", kind: .exactData, home: root.path, systemRoot: sys))
    }
    func testOrphansAreDataWhoseAppIsGoneAndNeverThatOfInstalledOrAppleApps() throws {
        let path = try app("Editor")
        _ = try directory("Applications/Editor.app/Contents/PlugIns/Share.appex/Contents")
        try write(["CFBundleIdentifier": "org.example.Editor.share"], to: "Applications/Editor.app/Contents/PlugIns/Share.appex/Contents/Info.plist")
        let gone = try directory("Library/Containers/org.gone.app").path
        let goneCache = try directory("Library/Caches/org.gone.app").path
        let goneTemp = try directory("var/C/org.gone.app.helper").path
        _ = try directory("var/T")
        for kept in ["Library/Containers/org.example.Editor", "Library/Containers/org.example.Editor.share", "Library/Containers/com.apple.Notes",
                     "Library/Containers/org.elsewhere.app", "Library/Caches/pnpm", "Library/Caches/two.parts", "Library/Group Containers/TEAM123456.org.example.suite",
                     "Library/Group Containers/group.com.apple.notes"] { _ = try directory(kept) }
        let goneGroup = try directory("Library/Group Containers/GONE123456.org.gone.app").path
        _ = try directory("Library/LaunchAgents")
        try write(["Label": "org.gone.agent", "Program": root.path + "/missing/agent"], to: "Library/LaunchAgents/org.gone.agent.plist")
        try write(["Label": "org.live.agent", "Program": "/usr/bin/true"], to: "Library/LaunchAgents/org.live.agent.plist")
        _ = try directory("sys/usr/local/bin")
        try FileManager.default.createSymbolicLink(atPath: root.path + "/sys/usr/local/bin/gone", withDestinationPath: "/Applications/Gone Example.app/Contents/MacOS/gone")
        try FileManager.default.createSymbolicLink(atPath: root.path + "/sys/usr/local/bin/live", withDestinationPath: "/usr/bin/true")
        // An app outside the usual folders, known only through Spotlight, and a vendor that is still present.
        let elsewhere = try directory("Shared/Elsewhere.app/Contents").deletingLastPathComponent().path
        try write(["CFBundleIdentifier": "org.elsewhere.app"], to: "Shared/Elsewhere.app/Contents/Info.plist")
        let sameVendor = try directory("Library/Containers/org.example.retired").path
        _ = try directory("var/T/org.gone.app.lock")
        let apps = try inventory()
        let plan = try UninstallPlan.orphans(allApplications: apps, home: root.path, temporaryDirectory: root.path + "/var/T/", systemRoot: root.path + "/sys",
                                             signature: { $0 == path ? ("TEAM123456", []) : (nil, []) }, otherApplications: { [path, elsewhere] })
        XCTAssertTrue(plan.applications.isEmpty)
        XCTAssertEqual(Set(plan.artifacts.map(\.path)), [gone, goneCache, goneTemp, goneGroup, sameVendor, root.path + "/Library/LaunchAgents/org.gone.agent.plist", root.path + "/sys/usr/local/bin/gone"])
        XCTAssertEqual(plan.artifacts.first { $0.path == gone }?.kind, .exactData)
        XCTAssertEqual(plan.artifacts.first { $0.path == goneCache }?.kind, .reviewData)
        XCTAssertEqual(plan.artifacts.first { $0.path == sameVendor }?.kind, .reviewData)
        // Without a trustworthy Spotlight nothing is preselected.
        let blind = try UninstallPlan.orphans(allApplications: apps, home: root.path, temporaryDirectory: root.path + "/var/T/", systemRoot: root.path + "/sys",
                                              signature: { _ in (nil, []) }, otherApplications: { nil })
        XCTAssertFalse(blind.artifacts.contains { $0.kind == .exactData && $0.path.contains("/Containers/") })
        XCTAssertEqual(plan.artifacts.first { $0.path == goneGroup }?.kind, .reviewData)
        let selected = Set(plan.artifacts.map(\.id))
        XCTAssertEqual(try plan.validatedTargets(selected: selected, currentApplications: apps).count, 7)
        // The app comes back before the user confirms: its data is no longer an orphan.
        _ = try app("Gone", id: "org.gone.app")
        XCTAssertThrowsError(try plan.validatedTargets(selected: selected, currentApplications: try inventory()))
    }
}
