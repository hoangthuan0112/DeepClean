import Foundation

public struct HistoryStore: Sendable {
    public let directory: URL
    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Deep Clean", isDirectory: true)
    }
    public func load() throws -> [ScanResult] {
        let file = directory.appendingPathComponent("history.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([ScanResult].self, from: Data(contentsOf: file))
    }
    /// Số lượt quét giữ lại mặc định; người dùng đổi trong Cài đặt (khóa `historyLimit`).
    public static let defaultLimit = 30
    public func record(_ result: ScanResult, limit: Int = HistoryStore.defaultLimit) throws -> [ScanResult] {
        var history = try load()
        history.append(Self.comparing(result, to: history.last))
        history = Array(history.suffix(max(1, limit)))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(history).write(to: directory.appendingPathComponent("history.json"), options: .atomic)
        return history
    }
    /// Xóa toàn bộ lịch sử quét đã lưu (không đụng tới script hay nhật ký gỡ cài đặt).
    public func clear() throws {
        let file = directory.appendingPathComponent("history.json")
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
    public static func comparing(_ result: ScanResult, to previous: ScanResult?) -> ScanResult {
        var next = result
        let old = Dictionary((previous?.items ?? []).map { ($0.id, $0.size) }, uniquingKeysWith: { a, _ in a })
        for index in next.items.indices {
            next.items[index].previousSize = old[next.items[index].id]
            next.items[index].isNew = previous != nil && old[next.items[index].id] == nil
        }
        return next
    }
}
