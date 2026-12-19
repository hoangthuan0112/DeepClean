import Foundation
import Darwin

/// POSIX spelling is important: Foundation deliberately abbreviates /private/tmp to /tmp.
/// $TMPDIR có dấu / ở cuối và /var là symlink tới /private/var: chuẩn hóa để khớp đường dẫn thật.
public func userTemporaryDirectory(_ temp: String = NSTemporaryDirectory()) -> String {
    physicalPath(temp.hasSuffix("/") && temp.count > 1 ? String(temp.dropLast()) : temp)
}
public func physicalPath(_ path: String) -> String {
    guard let pointer = realpath(path, nil) else { return path }
    defer { free(pointer) }
    return String(cString: pointer)
}

public let mebibyte: Int64 = 1_048_576
public let binarySizesKey = "binarySizes"
public func bytes(_ value: Int64) -> String {
    let formatter = ByteCountFormatter()
    // Cài đặt "Đơn vị dung lượng": mặc định thập phân như Finder (1 GB = 1000 MB).
    formatter.countStyle = UserDefaults.standard.bool(forKey: binarySizesKey) ? .binary : .file
    formatter.allowsNonnumericFormatting = false // "0 byte" thay vì "Zero KB"
    return formatter.string(fromByteCount: value)
}
public func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
/// Chuỗi AppleScript trong nháy kép (lời nhắc đã dịch có thể chứa " hoặc \).
func appleScriptQuote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
public func displayPath(_ path: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
    path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}
public enum Category: String, Codable, Sendable { case safe, review }
public enum Scope: String, Codable, Sendable {
    case project, installed, global
    public var title: String {
        switch self { case .project: return localized("Trong dự án"); case .installed: return localized("Gói & phiên bản"); case .global: return localized("Cache toàn cục") }
    }
}
public struct CleanAction: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case official, manual, guide, unavailable }
    public var kind: Kind
    public var command: String
    public var cwd: String?
    public var prelude: String?
    /// Điều kiện shell kiểm tra lại ngay trước khi xóa (mục `manual`); thất bại thì bỏ qua mục, không xóa.
    public var guardCheck: String?
    public init(kind: Kind, command: String = "", cwd: String? = nil, prelude: String? = nil, guardCheck: String? = nil) {
        self.kind = kind; self.command = command; self.cwd = cwd; self.prelude = prelude; self.guardCheck = guardCheck
    }
}
public struct ScanItem: Identifiable, Codable, Sendable {
    public var id: String { ruleID + "|" + path }
    public var ruleID: String
    public var title: String
    public var tool: String
    public var path: String
    public var scope: Scope
    public var category: Category
    public var impact: String
    public var clean: CleanAction
    public var size: Int64
    public var modifiedAt: Date?
    public var previousSize: Int64?
    public var isNew: Bool = false
    /// true: du không đọc được toàn bộ thư mục, `size` là mức tối thiểu. Optional để đọc được lịch sử cũ.
    public var partialSize: Bool?
    /// true: chứa dữ liệu không tạo lại được (bản lưu trữ, máy ảo, lịch sử). Optional để đọc được lịch sử cũ.
    public var permanent: Bool?
    public var permanentLoss: Bool { permanent == true }
    public var delta: Int64 { size - (previousSize ?? size) }
    /// "≥ 1,2 GB" khi chỉ đo được một phần thư mục.
    public var sizeText: String { (partialSize == true ? "≥ " : "") + bytes(size) }
    public var selectable: Bool { clean.kind == .official || clean.kind == .manual }
    public init(ruleID: String, title: String, tool: String, path: String, scope: Scope, category: Category, impact: String, clean: CleanAction, size: Int64 = 0, modifiedAt: Date? = nil) {
        self.ruleID = ruleID; self.title = title; self.tool = tool; self.path = path
        self.scope = scope; self.category = category; self.impact = impact; self.clean = clean
        self.size = size; self.modifiedAt = modifiedAt
    }
}
public struct SkippedPath: Codable, Sendable, Identifiable {
    public var id: String { path + reason }
    public let path: String
    public let reason: String
    public init(path: String, reason: String) { self.path = path; self.reason = reason }
}
public struct ScanResult: Codable, Sendable, Identifiable {
    public let id: UUID
    public let date: Date
    public var items: [ScanItem]
    public var skipped: [SkippedPath]
    public var visited: Int
    public var total: Int64 { uniqueBytes(items) }
    public init(items: [ScanItem], skipped: [SkippedPath] = [], visited: Int = 0) {
        id = UUID(); date = Date(); self.items = items; self.skipped = skipped; self.visited = visited
    }
}
/// Parent/child entries are not added twice. Hard links and prune commands can still reduce recovery.
public func uniqueBytes(_ items: [ScanItem]) -> Int64 {
    var roots: [String] = []
    var total: Int64 = 0
    for item in items.sorted(by: { $0.path.count < $1.path.count }) {
        if roots.contains(where: { item.path == $0 || item.path.hasPrefix($0 + "/") }) { continue }
        roots.append(item.path); total += item.size
    }
    return total
}
public enum ScanPhase: Int, Sendable {
    case starting, global, installed, projects, sizing
}
public struct ScanProgress: Sendable {
    public let message: String
    public let visited: Int
    public let found: Int
    public let fraction: Double?
    public let phase: ScanPhase
    public let counts: [Scope: Int]
    public let measuredBytes: Int64
    public let includedScopes: Set<Scope>
    public init(_ message: String, visited: Int = 0, found: Int = 0, fraction: Double? = nil,
                phase: ScanPhase = .starting, counts: [Scope: Int] = [:], measuredBytes: Int64 = 0,
                includedScopes: Set<Scope> = [.global, .installed, .project]) {
        self.message = message; self.visited = visited; self.found = found; self.fraction = fraction
        self.phase = phase; self.counts = counts; self.measuredBytes = measuredBytes; self.includedScopes = includedScopes
    }
}
struct OfficialRule: Codable, Sendable {
    var requires: String?
    var local: String?
    var projectFile: String?
    var cmd: String
}
struct Rule: Codable, Sendable {
    var id: String; var title: String; var tool: String
    var paths: [String]?; var names: [String]?; var markers: [String]?; var inside: [String]?
    /// Khớp tên thư mục theo tiền tố/hậu tố, cho các biến thể như `DerivedData-Dev.noindex`.
    var namePrefixes: [String]?; var nameSuffixes: [String]?
    /// Như `markers` nhưng khớp theo hậu tố tên tệp trong thư mục cha (vd `.xcodeproj`).
    var markerSuffixes: [String]?
    var excludeIfMarkers: [String]?
    /// Quy tắc ngoài home: chỉ chạy khi bật "Quét chuyên sâu".
    var deep: Bool?
    /// Xóa là mất hẳn dữ liệu không tạo lại được. Chỉ đi cùng category "review".
    var permanent: Bool?
    var subdirsOf: String?; var subdirPrefix: String?; var subdirPattern: String?; var subdirVersion: String?; var subdirInner: [String]?
    var category: Category; var impact: String
    var lockedCategory: Category?; var lockedImpact: String?
    var official: OfficialRule?; var manualAllowed: Bool?; var guide: String?; var prelude: String?
    /// Tên thư mục có thuộc quy tắc này không (tên chính xác, hoặc tiền tố/hậu tố).
    func matches(name: String) -> Bool {
        if names?.contains(name) == true { return true }
        if namePrefixes?.contains(where: name.hasPrefix) == true { return true }
        return nameSuffixes?.contains(where: name.hasSuffix) == true
    }
}
struct RuleCatalog: Codable, Sendable {
    var global: [Rule]; var project: [Rule]
    var neverDescend: [String]; var neverNames: [String]; var neverSuffix: [String]
    var skipped: [SkippedPath]
    static func load(home: String, temp: String = NSTemporaryDirectory()) throws -> RuleCatalog {
        guard let url = Bundle.module.url(forResource: "rules", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
        let raw = try String(contentsOf: url, encoding: .utf8)
        // Substitute after decoding, so a home directory containing quotes stays valid JSON.
        let catalog = try JSONDecoder().decode(RuleCatalog.self, from: Data(raw.utf8))
        let tempRoot = userTemporaryDirectory(temp)
        let encoder = JSONEncoder()
        let object = try JSONSerialization.jsonObject(with: encoder.encode(catalog))
        func expand(_ value: Any) -> Any {
            if let s = value as? String {
                return s.replacingOccurrences(of: "__DC_HOME__", with: home).replacingOccurrences(of: "__DC_TMP__", with: tempRoot)
            }
            if let a = value as? [Any] { return a.map(expand) }
            if let d = value as? [String: Any] { return d.mapValues(expand) }
            return value
        }
        return try JSONDecoder().decode(RuleCatalog.self, from: JSONSerialization.data(withJSONObject: expand(object)))
    }
}
