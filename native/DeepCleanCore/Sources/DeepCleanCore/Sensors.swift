import Foundation
import Darwin
import IOKit

/// Một quạt: tốc độ hiện tại và khoảng tốc độ hệ thống cho phép (vòng/phút).
public struct Fan: Sendable, Equatable {
    public let rpm: Double
    public let min: Double
    public let max: Double
    public init(rpm: Double, min: Double, max: Double) { self.rpm = rpm; self.min = min; self.max = max }
    /// Mức quay so với tối đa, luôn trong 0…1.
    public var fraction: Double { max > 0 ? Swift.min(1, Swift.max(0, rpm / max)) : 0 }
}

/// CPU, nhiệt độ và quạt cho widget trên thanh menu.
public struct SensorSnapshot: Sendable, Equatable {
    /// Mức dùng CPU của mọi nhân từ lần đọc trước, 0…1. Lần đọc đầu tiên chưa có.
    public var cpuUsage: Double?
    /// Nhiệt độ CPU (°C), trung bình các cảm biến nhân. Không đọc được thì nil.
    public var cpuTemperature: Double?
    /// Máy không quạt (MacBook Air) thì rỗng.
    public var fans: [Fan] = []
    public init(cpuUsage: Double? = nil, cpuTemperature: Double? = nil, fans: [Fan] = []) {
        self.cpuUsage = cpuUsage; self.cpuTemperature = cpuTemperature; self.fans = fans
    }
    /// Tốc độ trung bình các quạt (vòng/phút); máy không quạt thì nil.
    public var averageFanRPM: Double? { fans.isEmpty ? nil : fans.map(\.rpm).reduce(0, +) / Double(fans.count) }
}

/// Số tick CPU cộng dồn của mọi nhân (host_processor_info).
public struct CPUTicks: Sendable, Equatable {
    public var user: UInt64, system: UInt64, idle: UInt64, nice: UInt64
    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user; self.system = system; self.idle = idle; self.nice = nice
    }
    /// Mức bận giữa hai lần đọc. Bộ đếm lùi (vd. sau khi máy ngủ) hoặc không đổi thì nil.
    public static func usage(from a: CPUTicks, to b: CPUTicks) -> Double? {
        guard b.user >= a.user, b.system >= a.system, b.idle >= a.idle, b.nice >= a.nice else { return nil }
        let busy = Double((b.user - a.user) + (b.system - a.system) + (b.nice - a.nice))
        let total = busy + Double(b.idle - a.idle)
        return total > 0 ? Swift.min(1, Swift.max(0, busy / total)) : nil
    }

    public static func read() -> CPUTicks? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var t = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        for cpu in 0..<Int(count) {
            let base = cpu * Int(CPU_STATE_MAX)
            // Bộ đếm là UInt32 nhưng được trả về dưới dạng integer_t.
            func tick(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[base + Int(state)])) }
            t.user += tick(CPU_STATE_USER); t.system += tick(CPU_STATE_SYSTEM)
            t.idle += tick(CPU_STATE_IDLE); t.nice += tick(CPU_STATE_NICE)
        }
        return t
    }
}

public enum CPUTemperature {
    /// Khoá nhiệt độ CPU trên máy Intel, theo thứ tự ưu tiên.
    static let intelKeys = ["TC0P", "TC0D", "TC0E", "TC0F", "TC0C"]

    /// Có phải khoá nhiệt nhân CPU Apple Silicon không: "Tp…" cụm hiệu năng, "Te…" cụm tiết kiệm điện.
    /// Các đời chip đặt tên số khác nhau (Tp09, Tp2a…) nên lọc theo tiền tố thay vì danh sách cứng.
    public static func isAppleSiliconCoreKey(_ key: String) -> Bool {
        key.count == 4 && (key.hasPrefix("Tp") || key.hasPrefix("Te"))
    }

    /// Nhiệt độ CPU từ các giá trị SMC đã đọc: trung bình các nhân Apple Silicon, nếu không có thì
    /// khoá Intel đầu tiên đọc được. Bỏ các số vô lý (cảm biến tắt báo 0 hoặc số rác).
    public static func from(_ values: [String: Double]) -> Double? {
        let plausible = values.filter { (1...130).contains($0.value) }
        let cores = plausible.filter { isAppleSiliconCoreKey($0.key) }.map(\.value)
        if !cores.isEmpty { return cores.reduce(0, +) / Double(cores.count) }
        return intelKeys.lazy.compactMap { plausible[$0] }.first
    }
}

/// Đọc CPU, nhiệt độ và quạt. Giữ kết nối SMC và lần đọc CPU trước, nên mỗi popover giữ một cái.
/// Không cần quyền đặc biệt: app không chạy sandbox nên mở được AppleSMC như Activity Monitor.
public final class SensorReader {
    private var smc = SMC()
    private var lastTicks: CPUTicks?
    /// Danh sách khoá nhiệt CPU, dò một lần vì SMC có cả nghìn khoá.
    private lazy var temperatureKeys: [String] = {
        guard let smc else { return [] }
        let cores = smc.allKeys().filter(CPUTemperature.isAppleSiliconCoreKey)
        return cores.isEmpty ? CPUTemperature.intelKeys : cores
    }()

    public init() {}

    public func read() -> SensorSnapshot {
        var s = SensorSnapshot()
        if let now = CPUTicks.read() {
            if let lastTicks { s.cpuUsage = CPUTicks.usage(from: lastTicks, to: now) }
            lastTicks = now
        }
        guard let smc else { return s }
        var temps: [String: Double] = [:]
        for key in temperatureKeys { temps[key] = smc.value(key) }
        s.cpuTemperature = CPUTemperature.from(temps)
        let count = Int(smc.value("FNum") ?? 0)
        s.fans = (0..<min(count, 4)).compactMap { i in
            guard let rpm = smc.value("F\(i)Ac") else { return nil }
            return Fan(rpm: max(0, rpm), min: smc.value("F\(i)Mn") ?? 0, max: smc.value("F\(i)Mx") ?? 0)
        }
        return s
    }
}

// MARK: - AppleSMC

/// Gói gọi AppleSMC qua IOKit (cùng cách smcFanControl, Stats). Chỉ đọc.
final class SMC {
    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0, dataAttributes: UInt8 = 0 }
    private typealias Bytes32 = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                 UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                 UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                 UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
    /// Bố cục phải khớp SMCKeyData_t của kernel (80 byte).
    private struct Param {
        var key: UInt32 = 0
        var version = Version()
        var pLimit = PLimit()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var index: UInt32 = 0
        var bytes: Bytes32 = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                              0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }
    private enum Command: UInt8 { case readBytes = 5, keyAtIndex = 8, keyInfo = 9 }

    private let connection: io_connect_t
    private var infoCache: [UInt32: KeyInfo] = [:]

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
        connection = conn
    }
    deinit { IOServiceClose(connection) }

    private func call(_ input: Param) -> Param? {
        var input = input
        var output = Param()
        var size = MemoryLayout<Param>.stride
        let r = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride, &output, &size)
        return r == KERN_SUCCESS && output.result == 0 ? output : nil
    }

    static func code(_ key: String) -> UInt32 { key.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
    static func name(_ code: UInt32) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, as: UTF8.self)
    }

    /// Giá trị số của một khoá, giải theo kiểu dữ liệu SMC báo về.
    func value(_ key: String) -> Double? {
        let code = Self.code(key)
        let info: KeyInfo
        if let cached = infoCache[code] { info = cached } else {
            var p = Param(); p.key = code; p.command = Command.keyInfo.rawValue
            guard let out = call(p) else { return nil }
            info = out.keyInfo; infoCache[code] = info
        }
        var p = Param(); p.key = code; p.keyInfo.dataSize = info.dataSize; p.command = Command.readBytes.rawValue
        guard let out = call(p) else { return nil }
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(min(info.dataSize, 32)))) }
        return Self.decode(type: Self.name(info.dataType), bytes: bytes)
    }

    static func decode(type: String, bytes b: [UInt8]) -> Double? {
        func be(_ n: Int) -> UInt64? { b.count >= n ? b.prefix(n).reduce(0) { $0 << 8 | UInt64($1) } : nil }
        switch type {
        case "flt ": return b.count >= 4 ? Double(Float(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24)) : nil
        case "fpe2": return be(2).map { Double($0) / 4 }
        case "sp78": return be(2).map { Double(Int16(bitPattern: UInt16($0))) / 256 }
        case "ui8 ": return be(1).map { Double($0) }
        case "ui16": return be(2).map { Double($0) }
        case "ui32": return be(4).map { Double($0) }
        default: return nil
        }
    }

    func allKeys() -> [String] {
        let count = Int(value("#KEY") ?? 0)
        return (0..<count).compactMap { i in
            var p = Param(); p.command = Command.keyAtIndex.rawValue; p.index = UInt32(i)
            return call(p).map { Self.name($0.key) }
        }
    }
}
