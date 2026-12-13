import Foundation
import Darwin

/// Dung lượng một ổ đĩa (mặc định ổ khởi động), đọc qua URLResourceValues.
public struct DiskSpace: Sendable, Equatable {
    public let name: String
    public let total: Int64
    public let available: Int64
    public init(name: String, total: Int64, available: Int64) {
        self.name = name; self.total = total; self.available = available
    }
    /// Tỉ lệ đã dùng, luôn trong 0…1 kể cả khi hệ thống báo số lạ.
    public var usedFraction: Double { total > 0 ? min(1, max(0, Double(total - available) / Double(total))) : 0 }
    public static func startup() -> DiskSpace? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else { return nil }
        return DiskSpace(name: values.volumeLocalizedName ?? "Macintosh HD", total: Int64(total),
                         available: values.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

/// Bộ nhớ đã dùng theo cách Activity Monitor: bộ nhớ app (internal − purgeable) + wired + nén.
public func memoryUsedBytes(internalPages: UInt64, purgeablePages: UInt64, wiredPages: UInt64,
                            compressedPages: UInt64, pageSize: UInt64) -> Int64 {
    let app = internalPages > purgeablePages ? internalPages - purgeablePages : 0
    let (pages, overflow) = (app + wiredPages + compressedPages).multipliedReportingOverflow(by: pageSize)
    return overflow ? Int64.max : Int64(clamping: pages)
}

/// Ảnh chụp tình trạng máy cho widget trên thanh menu. Chỉ đọc, không cần quyền đặc biệt.
public struct SystemSnapshot: Sendable {
    public var disk: DiskSpace?
    public var memoryTotal: Int64 = 0
    public var memoryUsed: Int64 = 0
    public var compressed: Int64 = 0
    public var swapTotal: Int64 = 0
    public var swapUsed: Int64 = 0
    /// kern.memorystatus_vm_pressure_level: 1 bình thường, 2 cảnh báo, 4 nghiêm trọng.
    public var pressure: Int = 1
    public init(disk: DiskSpace? = nil) { self.disk = disk }

    public var memoryFraction: Double { memoryTotal > 0 ? min(1, max(0, Double(memoryUsed) / Double(memoryTotal))) : 0 }
    /// Swap so với RAM: macOS tự nới tổng swap nên tỉ lệ "đã dùng / tổng" luôn cao và không có ý nghĩa.
    public var swapFraction: Double { memoryTotal > 0 ? min(1, max(0, Double(swapUsed) / Double(memoryTotal))) : 0 }

    public static func read() -> SystemSnapshot {
        var snapshot = SystemSnapshot(disk: DiskSpace.startup())
        snapshot.memoryTotal = Int64(clamping: ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = UInt64(vm_kernel_page_size)
            snapshot.compressed = Int64(clamping: UInt64(stats.compressor_page_count) * page)
            snapshot.memoryUsed = memoryUsedBytes(internalPages: UInt64(stats.internal_page_count),
                                                  purgeablePages: UInt64(stats.purgeable_count),
                                                  wiredPages: UInt64(stats.wire_count),
                                                  compressedPages: UInt64(stats.compressor_page_count), pageSize: page)
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            snapshot.swapTotal = Int64(clamping: swap.xsu_total); snapshot.swapUsed = Int64(clamping: swap.xsu_used)
        }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 { snapshot.pressure = Int(level) }
        return snapshot
    }
}

/// Sức khỏe ổ khởi động theo trạng thái SMART mà macOS tự theo dõi (`diskutil info -plist`).
public struct DiskHealth: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case verified, failing, unsupported, unknown }
    public let model: String
    public let smart: String
    public let solidState: Bool
    public init(model: String, smart: String, solidState: Bool) {
        self.model = model; self.smart = smart; self.solidState = solidState
    }
    public var status: Status {
        if smart == "Verified" { return .verified }
        if smart.localizedCaseInsensitiveContains("fail") { return .failing }
        return smart.isEmpty ? .unknown : .unsupported
    }
    public var title: String {
        switch status {
        case .verified: return localized("Tốt")
        case .failing: return localized("Sắp hỏng — sao lưu ngay")
        case .unsupported: return localized("Không hỗ trợ SMART")
        case .unknown: return localized("Không rõ")
        }
    }

    /// Ghép thông tin volume / physical store / ổ vật lý. Ổ APFS giữ tên và SMART ở ổ vật lý (vd. disk0).
    public static func from(volume: [String: Any], device: [String: Any]?) -> DiskHealth {
        let source = device ?? volume
        let model = (source["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? localized("Ổ khởi động")
        let smart = source["SMARTStatus"] as? String ?? volume["SMARTStatus"] as? String ?? ""
        return DiskHealth(model: model, smart: smart, solidState: source["SolidState"] as? Bool ?? true)
    }
    /// Tên physical store đầu tiên của một volume APFS (vd. "disk0s2").
    public static func physicalStore(of volume: [String: Any]) -> String? {
        (volume["APFSPhysicalStores"] as? [[String: Any]])?.first?["APFSPhysicalStore"] as? String
    }
    /// Đọc plist trong output của diskutil, bỏ qua mọi dòng thừa trước phần XML.
    public static func plist(fromDiskutilOutput output: String) -> [String: Any]? {
        guard let start = output.range(of: "<?xml") else { return nil }
        let data = Data(output[start.lowerBound...].utf8)
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    public static func read() -> DiskHealth? {
        guard let volume = info("/") else { return nil }
        let whole = physicalStore(of: volume).flatMap { info($0)?["ParentWholeDisk"] as? String }
        return from(volume: volume, device: whole.flatMap { info($0) })
    }
    private static func info(_ target: String) -> [String: Any]? {
        guard let result = try? ProcessRunner.run("/usr/sbin/diskutil", ["info", "-plist", target], timeout: 10),
              result.code == 0 else { return nil }
        return plist(fromDiskutilOutput: result.output)
    }
}
