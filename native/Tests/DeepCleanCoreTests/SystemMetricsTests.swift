import XCTest
@testable import DeepCleanCore

/// Số liệu cho widget thanh menu và các cài đặt chung (đơn vị dung lượng, giới hạn lịch sử).
final class SystemMetricsTests: XCTestCase {

    // MARK: Ổ đĩa

    func testDiskUsedFractionIsClampedAndHandlesZeroTotal() {
        XCTAssertEqual(DiskSpace(name: "HD", total: 1000, available: 250).usedFraction, 0.75, accuracy: 0.0001)
        XCTAssertEqual(DiskSpace(name: "HD", total: 0, available: 0).usedFraction, 0)
        // Hệ thống có thể báo "trống" lớn hơn tổng (purgeable): không được âm.
        XCTAssertEqual(DiskSpace(name: "HD", total: 1000, available: 1200).usedFraction, 0)
        XCTAssertEqual(DiskSpace(name: "HD", total: 1000, available: -5).usedFraction, 1)
    }

    func testStartupDiskIsReadable() throws {
        let disk = try XCTUnwrap(DiskSpace.startup())
        XCTAssertGreaterThan(disk.total, 0)
        XCTAssertGreaterThanOrEqual(disk.available, 0)
        XCTAssertFalse(disk.name.isEmpty)
    }

    // MARK: SMART

    private let volumePlist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>VolumeName</key><string>Macintosh HD</string>
      <key>MediaName</key><string></string>
      <key>SMARTStatus</key><string>Verified</string>
      <key>APFSPhysicalStores</key><array><dict><key>APFSPhysicalStore</key><string>disk0s2</string></dict></array>
    </dict></plist>
    """

    func testDiskutilPlistParsingIgnoresLeadingNoise() throws {
        let output = "diskutil: warning, something unrelated\n" + volumePlist
        let volume = try XCTUnwrap(DiskHealth.plist(fromDiskutilOutput: output))
        XCTAssertEqual(volume["VolumeName"] as? String, "Macintosh HD")
        XCTAssertEqual(DiskHealth.physicalStore(of: volume), "disk0s2")
        XCTAssertNil(DiskHealth.plist(fromDiskutilOutput: "Could not find disk: /nope"))
        XCTAssertNil(DiskHealth.plist(fromDiskutilOutput: "<?xml broken"))
    }

    func testHealthPrefersPhysicalDiskModelAndFallsBackToVolume() throws {
        let volume = try XCTUnwrap(DiskHealth.plist(fromDiskutilOutput: volumePlist))
        let device: [String: Any] = ["MediaName": "APPLE SSD AP0256Q", "SMARTStatus": "Verified", "SolidState": true]
        let health = DiskHealth.from(volume: volume, device: device)
        XCTAssertEqual(health.model, "APPLE SSD AP0256Q")
        XCTAssertEqual(health.status, .verified)
        XCTAssertEqual(health.title, "Tốt")

        // Không đọc được ổ vật lý: dùng SMART của volume, tên mặc định vì MediaName rỗng.
        let fallback = DiskHealth.from(volume: volume, device: nil)
        XCTAssertEqual(fallback.model, "Ổ khởi động")
        XCTAssertEqual(fallback.status, .verified)
    }

    func testSmartStatusMapping() {
        func status(_ smart: String) -> DiskHealth.Status { DiskHealth(model: "X", smart: smart, solidState: true).status }
        XCTAssertEqual(status("Verified"), .verified)
        XCTAssertEqual(status("Failing"), .failing)
        XCTAssertEqual(status("About to Fail"), .failing)
        XCTAssertEqual(status("Not Supported"), .unsupported)
        XCTAssertEqual(status(""), .unknown)
        XCTAssertEqual(DiskHealth(model: "X", smart: "Failing", solidState: true).title, "Sắp hỏng — sao lưu ngay")
    }

    // MARK: Bộ nhớ & swap

    func testMemoryUsedMatchesActivityMonitorFormula() {
        // (internal − purgeable) + wired + compressed, nhân kích thước trang.
        XCTAssertEqual(memoryUsedBytes(internalPages: 1000, purgeablePages: 200, wiredPages: 300,
                                       compressedPages: 100, pageSize: 16384), (800 + 300 + 100) * 16384)
        // Purgeable lớn hơn internal không được làm âm.
        XCTAssertEqual(memoryUsedBytes(internalPages: 10, purgeablePages: 50, wiredPages: 5,
                                       compressedPages: 0, pageSize: 4096), 5 * 4096)
        XCTAssertEqual(memoryUsedBytes(internalPages: .max, purgeablePages: 0, wiredPages: 0,
                                       compressedPages: 0, pageSize: 16384), .max)
    }

    func testSwapFractionIsRelativeToRAMNotSwapFile() {
        var snapshot = SystemSnapshot()
        snapshot.memoryTotal = 16 * 1_073_741_824
        snapshot.swapTotal = 7 * 1_073_741_824
        snapshot.swapUsed = 4 * 1_073_741_824
        // 4/16 RAM = 25 %, không phải 4/7 swap file ≈ 57 %.
        XCTAssertEqual(snapshot.swapFraction, 0.25, accuracy: 0.0001)
        snapshot.memoryUsed = 20 * 1_073_741_824
        XCTAssertEqual(snapshot.memoryFraction, 1)
        XCTAssertEqual(SystemSnapshot().swapFraction, 0)
        XCTAssertEqual(SystemSnapshot().memoryFraction, 0)
    }

    func testLiveSnapshotIsSane() {
        let snapshot = SystemSnapshot.read()
        XCTAssertGreaterThan(snapshot.memoryTotal, 0)
        XCTAssertGreaterThan(snapshot.memoryUsed, 0)
        XCTAssertLessThanOrEqual(snapshot.compressed, snapshot.memoryTotal)
        XCTAssertGreaterThanOrEqual(snapshot.swapUsed, 0)
        XCTAssertTrue([1, 2, 4].contains(snapshot.pressure), "pressure = \(snapshot.pressure)")
        XCTAssertNotNil(snapshot.disk)
    }

    // MARK: Cài đặt chung

    func testByteUnitsFollowSetting() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: binarySizesKey)
        defer { if let saved { defaults.set(saved, forKey: binarySizesKey) } else { defaults.removeObject(forKey: binarySizesKey) } }

        defaults.set(false, forKey: binarySizesKey)
        let decimal = bytes(1_000_000_000)
        defaults.set(true, forKey: binarySizesKey)
        let binary = bytes(1_000_000_000)
        XCTAssertNotEqual(decimal, binary, "1 tỉ byte phải là 1 GB (thập phân) nhưng < 1 GB (nhị phân)")
        XCTAssertTrue(decimal.contains("1"))
        XCTAssertFalse(bytes(0).localizedCaseInsensitiveContains("zero"), "0 phải hiện dạng số, không phải chữ")
    }

    func testHistoryLimitAndClear() throws {
        let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("deep-clean-history-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory)
        for _ in 0..<12 { _ = try store.record(.init(items: []), limit: 10) }
        XCTAssertEqual(try store.load().count, 10)
        // Giới hạn tối thiểu là 1 dù cài đặt hỏng.
        XCTAssertEqual(try store.record(.init(items: []), limit: 0).count, 1)
        try store.clear()
        XCTAssertEqual(try store.load().count, 0)
        try store.clear() // xóa khi không có file không được lỗi
    }
}
