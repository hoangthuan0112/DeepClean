import XCTest
@testable import DeepCleanCore

/// Kiểm tra lại 4 lỗi của logic quét sâu.
final class ScannerRegressionTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("deep-clean-regression-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: physicalPath(root.path))
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    func project(_ suffix: String, bytes: Int = 2 * Int(mebibyte)) throws -> URL {
        let dir = root.appendingPathComponent(suffix)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("package.json"))
        try Data().write(to: dir.appendingPathComponent("package-lock.json"))
        try Data(count: bytes).write(to: dir.appendingPathComponent("node_modules/blob"))
        return dir.appendingPathComponent("node_modules")
    }
    func scan(roots: [URL]? = nil, maxDepth: Int = 14) throws -> ScanResult {
        try Scanner(configuration: .init(home: root, roots: roots, includeGlobal: false, minimumBytes: 0, maxDepth: maxDepth)).scan()
    }

    // Lỗi 1: quét từ home không được đi vào Desktop/Documents/Downloads (macOS sẽ hỏi quyền).
    func testPromptFoldersAreSkippedFromHomeButScannedWhenChosen() throws {
        for folder in Scanner.promptFolders { try project(folder + "/app") }
        let visible = try project("Code/app")

        let fromHome = try scan()
        XCTAssertEqual(fromHome.items.map(\.path), [visible.path])
        for folder in Scanner.promptFolders {
            XCTAssertTrue(fromHome.skipped.contains { $0.path == root.path + "/" + folder }, folder)
        }

        // Người dùng tự chọn thư mục (qua NSOpenPanel) thì được quét.
        let chosen = try scan(roots: [root.appendingPathComponent("Documents")])
        XCTAssertEqual(chosen.items.map(\.path), [root.path + "/Documents/app/node_modules"])
    }

    // Lỗi 2: bản Node mặc định của nvm không được gợi ý gỡ, kể cả khi `node` trên PATH là bản khác.
    func testNvmDefaultVersionIsProtected() throws {
        let nvm = root.appendingPathComponent(".nvm")
        try FileManager.default.createDirectory(at: nvm, withIntermediateDirectories: true)
        try Data("""
        nvm() { if [ "$1" = version ] && [ "$2" = default ]; then echo v18.20.0; else return 3; fi; }
        """.utf8).write(to: nvm.appendingPathComponent("nvm.sh"))
        let kept = Scanner.protectedNodeVersions(nvmDirectory: nvm.path)
        XCTAssertTrue(kept.contains("v18.20.0"), "\(kept)")
        XCTAssertFalse(kept.contains("v16.0.0"))
    }

    func testNvmWithoutScriptProtectsNothingFromNvm() {
        let kept = Scanner.protectedNodeVersions(nvmDirectory: root.path + "/missing")
        XCTAssertTrue(kept.allSatisfy { $0.hasPrefix("v") })
        XCTAssertFalse(kept.contains("v18.20.0"))
    }

    // Lỗi 3: một thư mục con không đọc được không làm mất cả mục.
    func testPartiallyReadableDirectoryIsKeptAsMinimumSize() throws {
        let modules = try project("app")
        let locked = modules.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(count: 1_000_000).write(to: locked.appendingPathComponent("hidden"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let result = try scan()
        let item = try XCTUnwrap(result.items.first { $0.path == modules.path })
        XCTAssertEqual(item.partialSize, true)
        XCTAssertGreaterThanOrEqual(item.size, 2 * mebibyte)
        XCTAssertTrue(item.sizeText.hasPrefix("≥ "))
        XCTAssertFalse(result.skipped.contains { $0.path == modules.path })
    }

    func testFullyReadableDirectoryIsNotMarkedPartial() throws {
        let modules = try project("app")
        let item = try XCTUnwrap(try scan().items.first { $0.path == modules.path })
        XCTAssertNil(item.partialSize)
        XCTAssertFalse(item.sizeText.hasPrefix("≥"))
    }

    // Lỗi 4: thư mục vượt giới hạn độ sâu phải được báo, không bỏ qua trong im lặng.
    func testDirectoriesBeyondDepthLimitAreReported() throws {
        try project("a/b/c/deep")
        let shallow = try project("shallow")
        let result = try scan(maxDepth: 2)
        XCTAssertEqual(result.items.map(\.path), [shallow.path])
        XCTAssertTrue(result.skipped.contains { $0.path == root.path + "/a/b/c" && $0.reason.contains("Sâu hơn 2 cấp") }, "\(result.skipped)")
    }

    func testDepthReportIsCapped() throws {
        for i in 0..<25 { try FileManager.default.createDirectory(at: root.appendingPathComponent("x/n\(i)"), withIntermediateDirectories: true) }
        let result = try scan(maxDepth: 1)
        let deep = result.skipped.filter { $0.reason.contains("Sâu hơn 1 cấp") }
        XCTAssertEqual(deep.count, 20)
        XCTAssertTrue(result.skipped.contains { $0.reason.contains("Còn 5 thư mục khác") })
    }
}
