import XCTest
@testable import DeepCleanCore

/// Giải phóng RAM / thu hồi swap: gom tiến trình theo ứng dụng và đọc kết quả purge.
final class MemoryReclaimTests: XCTestCase {

    private let chrome = RunningAppRef(pid: 100, bundlePath: "/Applications/Google Chrome.app", name: "Google Chrome", bundleID: "com.google.Chrome")
    private let notes = RunningAppRef(pid: 200, bundlePath: "/System/Applications/Notes.app", name: "Notes", bundleID: "com.apple.Notes")

    func testHelpersInsideBundleAreCountedWithTheirApp() {
        let processes = [
            ProcessMemory(pid: 100, path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", footprint: 500),
            ProcessMemory(pid: 101, path: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", footprint: 300),
            ProcessMemory(pid: 200, path: "/System/Applications/Notes.app/Contents/MacOS/Notes", footprint: 900),
            // Không thuộc app nào trong danh sách: bỏ qua.
            ProcessMemory(pid: 300, path: "/usr/libexec/trustd", footprint: 10_000),
            // Cùng tiền tố tên nhưng là bundle khác: không được tính cho Chrome.
            ProcessMemory(pid: 400, path: "/Applications/Google Chrome.app.bak/Contents/MacOS/x", footprint: 7_000),
        ]
        let result = MemoryReclaim.consumers(apps: [chrome, notes], processes: processes)
        XCTAssertEqual(result.map(\.name), ["Notes", "Google Chrome"])
        XCTAssertEqual(result[1].footprint, 800)
        XCTAssertEqual(result[1].processCount, 2)
        XCTAssertEqual(result[0].processCount, 1)
    }

    func testNestedBundleBelongsToDeepestApp() {
        let inner = RunningAppRef(pid: 11, bundlePath: "/Applications/Outer.app/Contents/Library/Inner.app", name: "Inner", bundleID: nil)
        let outer = RunningAppRef(pid: 10, bundlePath: "/Applications/Outer.app", name: "Outer", bundleID: nil)
        let result = MemoryReclaim.consumers(apps: [outer, inner], processes: [
            ProcessMemory(pid: 11, path: inner.bundlePath + "/Contents/MacOS/Inner", footprint: 40),
            ProcessMemory(pid: 10, path: outer.bundlePath + "/Contents/MacOS/Outer", footprint: 10),
        ])
        XCTAssertEqual(result.first { $0.name == "Inner" }?.footprint, 40)
        XCTAssertEqual(result.first { $0.name == "Outer" }?.footprint, 10)
    }

    func testAppsWithoutReadableProcessesStayListedAndDuplicatesCollapse() {
        let result = MemoryReclaim.consumers(apps: [notes, notes], processes: [])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].footprint, 0)
        XCTAssertEqual(result[0].processCount, 0)
    }

    func testFootprintSumDoesNotOverflow() {
        let result = MemoryReclaim.consumers(apps: [chrome], processes: [
            ProcessMemory(pid: 100, path: chrome.bundlePath + "/a", footprint: .max),
            ProcessMemory(pid: 101, path: chrome.bundlePath + "/b", footprint: 5),
        ])
        XCTAssertEqual(result[0].footprint, .max)
    }

    func testOwnProcessIsReadable() throws {
        let pid = getpid()
        XCTAssertNotNil(MemoryReclaim.executablePath(pid))
        let bytes = try XCTUnwrap(MemoryReclaim.footprint(pid))
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertTrue(MemoryReclaim.readProcesses().contains { $0.pid == pid })
    }

    func testPurgeOutcomeClassification() {
        XCTAssertEqual(MemoryPurge.outcome(code: 0, output: "", timedOut: false), .done)
        XCTAssertEqual(MemoryPurge.outcome(code: 1, output: "execution error: User canceled. (-128)", timedOut: false), .cancelled)
        XCTAssertEqual(MemoryPurge.outcome(code: 1, output: "", timedOut: false), .failed("purge kết thúc với mã 1."))
        if case .failed = MemoryPurge.outcome(code: 0, output: "", timedOut: true) {} else { XCTFail("timeout must fail") }
        XCTAssertTrue(MemoryPurge.appleScript.contains("with administrator privileges"))
        XCTAssertTrue(MemoryPurge.appleScript.contains(MemoryPurge.executable))
    }

    func testReportComparesSnapshots() {
        var before = SystemSnapshot(); before.memoryUsed = 10_000; before.swapUsed = 4_000; before.compressed = 2_000
        var after = SystemSnapshot(); after.memoryUsed = 7_000; after.swapUsed = 4_500; after.compressed = 500
        let report = MemoryReclaimReport(before: before, after: after)
        XCTAssertEqual(report.memoryFreed, 3_000)
        XCTAssertEqual(report.swapFreed, -500)
        XCTAssertEqual(report.compressedFreed, 1_500)
    }
}
