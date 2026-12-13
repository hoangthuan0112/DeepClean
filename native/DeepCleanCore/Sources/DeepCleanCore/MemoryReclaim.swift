import Foundation
import Darwin

// Giải phóng RAM và thu hồi swap.
//
// macOS không có lệnh "thu hồi swap": trang đã ghi ra /private/var/vm chỉ được trả lại khi tiến
// trình giữ chúng đọc lại hoặc thoát, rồi dynamic_pager tự xóa tệp swap thừa. Xóa tệp swap bằng tay
// làm hỏng tiến trình đang chạy, nên Deep Clean không bao giờ đụng vào chúng. Hai việc làm được:
//   • `purge` xả bộ nhớ đệm đĩa (trang file-backed, inactive), để RAM trống cho trang swap quay về;
//   • thoát êm các ứng dụng chiếm nhiều bộ nhớ nhất: RAM, phần nén và phần swap của chúng được trả ngay.

/// Một ứng dụng đang chạy cùng các tiến trình phụ nằm trong bundle của nó (vd. Chrome Helper).
public struct MemoryConsumer: Sendable, Identifiable, Equatable {
    /// Đường dẫn bundle, cũng là khóa để chọn.
    public let id: String
    public let name: String
    public let bundleID: String?
    public let pid: pid_t
    /// Tổng "Bộ nhớ" theo Activity Monitor (phys_footprint): RAM + phần nén + phần đã ra swap.
    public var footprint: Int64
    public var processCount: Int
    public init(id: String, name: String, bundleID: String?, pid: pid_t, footprint: Int64, processCount: Int) {
        self.id = id; self.name = name; self.bundleID = bundleID; self.pid = pid
        self.footprint = footprint; self.processCount = processCount
    }
}

/// Ứng dụng đang chạy, lấy từ NSWorkspace ở tầng giao diện (lõi không phụ thuộc AppKit).
public struct RunningAppRef: Sendable, Equatable {
    public let pid: pid_t
    public let bundlePath: String
    public let name: String
    public let bundleID: String?
    public init(pid: pid_t, bundlePath: String, name: String, bundleID: String?) {
        self.pid = pid; self.bundlePath = bundlePath; self.name = name; self.bundleID = bundleID
    }
}

/// Một tiến trình: đường dẫn file thực thi và bộ nhớ nó chiếm.
public struct ProcessMemory: Sendable, Equatable {
    public let pid: pid_t
    public let path: String
    public let footprint: Int64
    public init(pid: pid_t, path: String, footprint: Int64) { self.pid = pid; self.path = path; self.footprint = footprint }
}

public enum MemoryReclaim {
    /// Gom tiến trình vào ứng dụng chứa file thực thi của nó. Bundle lồng nhau thuộc về bundle sâu nhất.
    /// Kết quả sắp theo bộ nhớ giảm dần; app không đọc được tiến trình nào vẫn có mặt với 0 byte.
    public static func consumers(apps: [RunningAppRef], processes: [ProcessMemory]) -> [MemoryConsumer] {
        // Bundle dài hơn đứng trước để khớp bundle sâu nhất trước.
        let ordered = apps.sorted { $0.bundlePath.count > $1.bundlePath.count }
        var totals: [String: (bytes: Int64, count: Int)] = [:]
        for process in processes {
            let owner = ordered.first { process.pid == $0.pid || process.path.hasPrefix($0.bundlePath + "/") }
            guard let owner else { continue }
            let current = totals[owner.bundlePath] ?? (0, 0)
            let (sum, overflow) = current.bytes.addingReportingOverflow(max(0, process.footprint))
            totals[owner.bundlePath] = (overflow ? Int64.max : sum, current.count + 1)
        }
        var seen = Set<String>()
        return apps.compactMap { app -> MemoryConsumer? in
            guard seen.insert(app.bundlePath).inserted else { return nil }
            let total = totals[app.bundlePath] ?? (0, 0)
            return MemoryConsumer(id: app.bundlePath, name: app.name, bundleID: app.bundleID, pid: app.pid,
                                  footprint: total.bytes, processCount: total.count)
        }
        .sorted { $0.footprint != $1.footprint ? $0.footprint > $1.footprint
                  : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Mọi tiến trình mà người dùng hiện tại đọc được. Tiến trình của root/người khác bị bỏ qua.
    public static func readProcesses() -> [ProcessMemory] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        // Dư chỗ cho tiến trình sinh ra giữa hai lần gọi.
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).compactMap { pid in
            guard pid > 0, let path = executablePath(pid), let bytes = footprint(pid) else { return nil }
            return ProcessMemory(pid: pid, path: path, footprint: bytes)
        }
    }

    public static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// phys_footprint — cột "Bộ nhớ" của Activity Monitor.
    public static func footprint(_ pid: pid_t) -> Int64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? Int64(clamping: info.ri_phys_footprint) : nil
    }
}

// MARK: - purge

public enum MemoryPurge {
    public static let executable = "/usr/sbin/purge"

    public enum Outcome: Sendable, Equatable {
        case done
        case cancelled
        case failed(String)
    }

    public static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: executable) }

    /// Script AppleScript chạy `purge` sau hộp thoại mật khẩu chuẩn của macOS (purge cần quyền root).
    public static var appleScript: String {
        "do shell script \"\(executable)\" with prompt \(appleScriptQuote(localized("Deep Clean cần quyền quản trị để xả bộ nhớ đệm và giải phóng RAM."))) with administrator privileges"
    }

    /// Phân loại kết quả của osascript: mã -128 là người dùng bấm Hủy.
    public static func outcome(code: Int32, output: String, timedOut: Bool) -> Outcome {
        if timedOut { return .failed(localized("purge chạy quá lâu và đã bị dừng.")) }
        if code == 0 { return .done }
        if output.contains("-128") || output.localizedCaseInsensitiveContains("User canceled") { return .cancelled }
        let message = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(message.isEmpty ? localized("purge kết thúc với mã \(code).") : message)
    }

    /// Chặn luồng cho tới khi purge xong (thường vài giây). Gọi ngoài main actor.
    public static func run() -> Outcome {
        guard isAvailable else { return .failed(localized("Không tìm thấy \(executable) trên máy này.")) }
        do {
            let result = try ProcessRunner.run("/usr/bin/osascript", ["-e", appleScript], timeout: 180)
            return outcome(code: result.code, output: result.output, timedOut: result.timedOut)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// So sánh hai ảnh chụp bộ nhớ trước và sau khi giải phóng.
public struct MemoryReclaimReport: Sendable, Equatable {
    public let memoryFreed: Int64
    public let swapFreed: Int64
    public let compressedFreed: Int64
    public init(before: SystemSnapshot, after: SystemSnapshot) {
        memoryFreed = before.memoryUsed - after.memoryUsed
        swapFreed = before.swapUsed - after.swapUsed
        compressedFreed = before.compressed - after.compressed
    }
}
