import Foundation

// Từ kết quả ping của ba chặng: tính % mất gói, kết luận lỗi nằm ở đâu, và ghi lại lịch sử.

/// Các lượt ping gần nhất của một chặng.
public struct PingWindow: Sendable, Equatable {
    public static let capacity = 60
    /// Mili giây; nil = mất gói.
    public private(set) var samples: [Double?] = []
    /// Chặng này đã từng trả lời. Nhiều router chặn ping: im lặng hoàn toàn không có nghĩa là hỏng.
    public private(set) var answers = false
    public init(_ samples: [Double?] = []) { samples.forEach { add($0) } }

    public mutating func add(_ milliseconds: Double?) {
        samples.append(milliseconds)
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
        if milliseconds != nil { answers = true }
    }
    public var lost: Int { samples.reduce(0) { $0 + ($1 == nil ? 1 : 0) } }
    /// Phần trăm mất gói, 0…100.
    public var loss: Double { samples.isEmpty ? 0 : Double(lost) / Double(samples.count) * 100 }
    public var last: Double? { samples.last ?? nil }
    public var median: Double? {
        let values = samples.compactMap { $0 }.sorted()
        return values.isEmpty ? nil : values[values.count / 2]
    }
    /// Năm lượt gần nhất đều mất: đang đứt hẳn, không đợi đủ phần trăm.
    public var isDown: Bool { samples.count >= 5 && samples.suffix(5).allSatisfy { $0 == nil } }
    /// Mất gói quá ngưỡng. Cần ít nhất 3 gói mất để một gói rớt lúc mới đo không thành báo động.
    public var isLossy: Bool { isDown || (lost >= 3 && loss > NetworkVerdict.lossLimit) }
}

/// Kết luận về mạng, bằng lời.
public enum NetworkVerdict: String, Codable, Sendable, CaseIterable {
    case measuring, offline, good, slow, weakWiFi, router, line, beyondModem, beyondRouter, provider, unknownLoss

    /// Trên mức này (%) là có sự cố.
    public static let lossLimit = 5.0

    /// Các router thường ưu tiên thấp việc trả lời ping, nên mất gói ở chặng giữa chỉ đáng tin
    /// khi Internet cũng mất gói. Lỗi nằm ở chặng gần nhất đã mất phần lớn số gói.
    public static func diagnose(router: PingWindow, middle: PingWindow?, middleIsProvider: Bool,
                                internet: PingWindow, wifiSignal: Int?) -> NetworkVerdict {
        guard internet.samples.count >= 5 else { return .measuring }
        if internet.isLossy {
            func blamed(_ window: PingWindow) -> Bool {
                window.answers && window.isLossy && (window.isDown || window.loss >= internet.loss / 2)
            }
            if blamed(router) { return wifiSignal != nil ? .weakWiFi : .router }
            if let middle, middle.answers {
                if blamed(middle) { return middleIsProvider ? .beyondModem : .line }
                return middleIsProvider ? .provider : .beyondModem
            }
            return router.answers ? .beyondRouter : .unknownLoss
        }
        if let wifiSignal, wifiSignal < -75 || (router.median ?? 0) > 30 { return .weakWiFi }
        if (internet.median ?? 0) > 150 { return .slow }
        return .good
    }

    public var isFault: Bool { ![.measuring, .good].contains(self) }

    public var title: String {
        switch self {
        case .measuring: return localized("Đang đo…")
        case .offline: return localized("Không có mạng")
        case .good: return localized("Mạng ổn")
        case .slow: return localized("Mạng phản hồi chậm")
        case .weakWiFi: return localized("Wi‑Fi yếu")
        case .router: return localized("Lỗi giữa máy và router")
        case .line: return localized("Lỗi giữa router và modem")
        case .beyondModem: return localized("Lỗi từ modem trở ra")
        case .beyondRouter: return localized("Lỗi từ router trở ra")
        case .provider: return localized("Lỗi phía nhà mạng")
        case .unknownLoss: return localized("Internet mất gói")
        }
    }
    public var advice: String {
        switch self {
        case .measuring: return localized("Cần vài giây để có đủ số liệu.")
        case .offline: return localized("Máy chưa kết nối với router nào.")
        case .good: return localized("Cả đường truyền trả lời đều, không mất gói đáng kể.")
        case .slow: return localized("Không mất gói nhưng ping ra Internet cao. Có thể đường truyền đang bị tải nặng.")
        case .weakWiFi: return localized("Sóng từ máy tới router kém. Lại gần router, đổi sang băng tần 5 GHz hoặc cắm dây.")
        case .router: return localized("Mất gói ngay trên dây tới router. Kiểm tra dây mạng, bộ chuyển đổi hoặc khởi động lại router.")
        case .line: return localized("Máy tới router vẫn tốt. Kiểm tra dây nối router với modem và khởi động lại modem.")
        case .beyondModem: return localized("Mạng trong nhà vẫn tốt. Khởi động lại modem; nếu chưa hết, báo nhà mạng.")
        case .beyondRouter: return localized("Máy tới router vẫn tốt. Kiểm tra modem, rồi báo nhà mạng.")
        case .provider: return localized("Mạng trong nhà và nút đầu tiên của nhà mạng vẫn tốt, lỗi nằm sâu hơn. Gửi lịch sử này cho nhà mạng.")
        case .unknownLoss: return localized("Router không trả lời ping nên chưa rõ lỗi nằm ở chặng nào.")
        }
    }
}

/// Một đợt mất gói quá ngưỡng.
public struct NetworkIncident: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let start: Date
    /// Lần cuối còn thấy mất gói.
    public var end: Date
    public var verdict: NetworkVerdict
    /// Mức mất gói cao nhất ra Internet, và mức của hai chặng kia đúng lúc đó (%).
    public var loss: Double
    public var routerLoss: Double?
    public var middleLoss: Double?
    public init(id: UUID = UUID(), start: Date, end: Date, verdict: NetworkVerdict, loss: Double,
                routerLoss: Double? = nil, middleLoss: Double? = nil) {
        self.id = id; self.start = start; self.end = end; self.verdict = verdict
        self.loss = loss; self.routerLoss = routerLoss; self.middleLoss = middleLoss
    }
}

/// Mở một sự cố khi mất gói quá 5%, đóng khi đã hồi phục.
public struct IncidentTracker: Sendable {
    public enum Change: Equatable, Sendable { case opened, updated, closed(NetworkIncident) }
    public private(set) var current: NetworkIncident?
    public init() {}

    public mutating func update(at now: Date, verdict: NetworkVerdict, router: PingWindow,
                                middle: PingWindow?, internet: PingWindow) -> Change? {
        if var incident = current {
            // Đóng ở mức thấp hơn ngưỡng mở, để mạng chập chờn quanh 5% không tạo hàng loạt sự cố.
            if !internet.isLossy && internet.loss <= 2 { return close() }
            if internet.last == nil { incident.end = now }
            if internet.loss > incident.loss {
                incident.loss = internet.loss
                incident.routerLoss = router.answers ? router.loss : nil
                incident.middleLoss = middle.flatMap { $0.answers ? $0.loss : nil }
                if internet.isLossy { incident.verdict = verdict }
            }
            current = incident
            return .updated
        }
        guard internet.isLossy else { return nil }
        current = NetworkIncident(start: now, end: now, verdict: verdict, loss: internet.loss,
                                  routerLoss: router.answers ? router.loss : nil,
                                  middleLoss: middle.flatMap { $0.answers ? $0.loss : nil })
        return .opened
    }
    /// Kết thúc sự cố đang mở (hồi phục, đổi mạng, máy ngủ).
    public mutating func close() -> Change? {
        guard let incident = current else { return nil }
        current = nil
        return .closed(incident)
    }
}

/// Số liệu gộp của một phút, là một dòng trong lịch sử.
public struct NetworkMinute: Codable, Sendable, Identifiable, Equatable {
    public struct Stage: Codable, Sendable, Equatable {
        public var sent = 0
        public var lost = 0
        /// Tổng thời gian đi về của các gói có trả lời, và gói chậm nhất (ms).
        public var total = 0.0
        public var slowest = 0.0
        public init() {}
        mutating func add(_ sample: Double?) {
            sent += 1
            if let sample { total += sample; slowest = max(slowest, sample) } else { lost += 1 }
        }
        public var loss: Double? { sent > 0 ? Double(lost) / Double(sent) * 100 : nil }
        public var average: Double? { sent > lost ? total / Double(sent - lost) : nil }
    }
    public let time: Date
    public var router = Stage()
    public var middle = Stage()
    public var internet = Stage()
    /// Byte đã tải trong phút đó.
    public var received = 0.0
    public var uploaded = 0.0
    public var id: Date { time }

    public init(containing date: Date) {
        time = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }
    public func contains(_ date: Date) -> Bool { date >= time && date < time.addingTimeInterval(60) }
    public mutating func add(router r: Double?, middle m: Double??, internet i: Double?) {
        router.add(r); internet.add(i)
        if let m { middle.add(m) }
    }
}

/// Lịch sử mạng trong thư mục dữ liệu của app: mỗi ngày một tệp, mỗi phút ghi nối một dòng.
public struct NetworkHistoryStore: Sendable {
    public static let daysKept = 7
    public static let incidentLimit = 200
    public let directory: URL
    public init(directory: URL) { self.directory = directory.appendingPathComponent("network", isDirectory: true) }

    private var incidentsFile: URL { directory.appendingPathComponent("incidents.json") }
    private func file(for date: Date) -> URL {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return directory.appendingPathComponent(String(format: "%04d-%02d-%02d.jsonl", parts.year!, parts.month!, parts.day!))
    }
    private func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    public func append(_ minute: NetworkMinute) throws {
        try prepare()
        let target = file(for: minute.time)
        if !FileManager.default.fileExists(atPath: target.path) {
            FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600])
            prune(now: minute.time)
        }
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: JSONEncoder().encode(minute) + Data("\n".utf8))
    }
    /// Đọc các phút từ `start`. Dòng hỏng (máy tắt giữa lúc ghi) được bỏ qua.
    public func minutes(since start: Date, now: Date = Date()) -> [NetworkMinute] {
        let decoder = JSONDecoder()
        var result: [NetworkMinute] = []
        var day = Calendar(identifier: .gregorian).startOfDay(for: start)
        while day <= now {
            if let data = try? Data(contentsOf: file(for: day)) {
                result += data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(NetworkMinute.self, from: Data($0)) }
            }
            guard let next = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result.filter { $0.time >= start }
    }
    public func incidents() -> [NetworkIncident] {
        (try? Data(contentsOf: incidentsFile)).flatMap { try? JSONDecoder().decode([NetworkIncident].self, from: $0) } ?? []
    }
    public func save(_ incidents: [NetworkIncident]) throws {
        try prepare()
        try JSONEncoder().encode(Array(incidents.suffix(Self.incidentLimit))).write(to: incidentsFile, options: .atomic)
    }
    public func clear() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
    private func prune(now: Date) {
        let oldest = file(for: now.addingTimeInterval(-Double(Self.daysKept) * 86_400)).lastPathComponent
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasSuffix(".jsonl") && name < oldest {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Bảng CSV mở được bằng Numbers/Excel. Tên cột tiếng Anh, thời gian ISO 8601 theo múi giờ máy.
    public static func csv(_ minutes: [NetworkMinute], timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "" }
        let header = "time,internet_loss_percent,internet_ping_ms,internet_slowest_ms,modem_loss_percent,modem_ping_ms,router_loss_percent,router_ping_ms,download_bytes,upload_bytes"
        let rows = minutes.map { m in
            [formatter.string(from: m.time), number(m.internet.loss), number(m.internet.average),
             number(m.internet.average == nil ? nil : m.internet.slowest),
             number(m.middle.loss), number(m.middle.average), number(m.router.loss), number(m.router.average),
             String(format: "%.0f", m.received), String(format: "%.0f", m.uploaded)].joined(separator: ",")
        }
        return ([header] + rows).joined(separator: "\n") + "\n"
    }
}
