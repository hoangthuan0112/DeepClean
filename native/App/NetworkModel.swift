import SwiftUI
import AppKit
@preconcurrency import UserNotifications
import DeepCleanCore

// Theo dõi mạng, dùng chung cho cả hai bản giao diện (trang Mạng, widget và chữ trên thanh menu).
// Lõi (ping, bộ đếm, kết luận, lịch sử) ở DeepCleanCore/NetworkProbe.swift và NetworkHealth.swift.

@MainActor
final class NetworkModel: ObservableObject {
    static let backgroundKey = "networkBackground"
    static let notifyKey = "networkNotify"
    static let menuSpeedKey = "menuBarNetworkSpeed"
    static let menuPingKey = "menuBarNetworkPing"
    static let menuLossKey = "menuBarNetworkLoss"
    static let modemKey = "networkModemAddress"

    @Published private(set) var path: NetworkPath?
    @Published private(set) var hops: NetworkHops?
    @Published private(set) var rate = NetworkRate()
    /// Tốc độ tải xuống các lượt gần nhất, cho đường nhỏ trên widget.
    @Published private(set) var downHistory: [Double] = []
    @Published private(set) var router = PingWindow()
    @Published private(set) var middle = PingWindow()
    @Published private(set) var internet = PingWindow()
    @Published private(set) var signal: Int?
    @Published private(set) var verdict = NetworkVerdict.measuring
    /// Các đợt mất gói, cũ trước.
    @Published private(set) var incidents: [NetworkIncident] = []
    /// Số liệu từng phút trong 24 giờ qua.
    @Published private(set) var minutes: [NetworkMinute] = []
    /// macOS đang chặn thông báo của Deep Clean.
    @Published private(set) var notificationsDenied = false

    // Cài đặt
    @Published var background = NetworkModel.stored(backgroundKey, default: true) { didSet { save(background, Self.backgroundKey) } }
    @Published var notifies = NetworkModel.stored(notifyKey, default: true) {
        didSet { save(notifies, Self.notifyKey); if notifies { askNotifications() } }
    }
    @Published var showsSpeed = NetworkModel.stored(menuSpeedKey, default: false) { didSet { save(showsSpeed, Self.menuSpeedKey) } }
    @Published var showsPing = NetworkModel.stored(menuPingKey, default: false) { didSet { save(showsPing, Self.menuPingKey) } }
    @Published var showsLoss = NetworkModel.stored(menuLossKey, default: false) { didSet { save(showsLoss, Self.menuLossKey) } }
    /// Địa chỉ modem nhập tay; rỗng = tự dò.
    @Published private(set) var modemAddress = UserDefaults.standard.string(forKey: modemKey) ?? ""

    let storage: NetworkHistoryStore
    private let demo: Bool
    private var started = false
    private var watchers = 0
    private var loop: Task<Void, Never>?
    private var tracker = IncidentTracker()
    private var minute: NetworkMinute?
    private var counters: (value: InterfaceCounters, at: Date)?
    private var discoveredAt = Date.distantPast
    private var lastTick: Date?
    private var asleep = false
    /// Bỏ qua kết quả ping tới lúc này: mạng cần vài giây để nối lại sau khi máy thức dậy.
    private var quietUntil = Date.distantPast
    private var notifiedAt = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    init(demo: Bool = !Set(["--preview", "--render-preview", "--self-check"]).isDisjoint(with: ProcessInfo.processInfo.arguments)) {
        storage = NetworkHistoryStore(directory: AppModel.storageDirectory); self.demo = demo
        if demo { loadDemo() }
    }

    // MARK: Vòng đo

    /// Gọi một lần khi app đã khởi động xong.
    func start() {
        guard !demo, !started else { return }
        started = true
        incidents = storage.incidents()
        let storage = storage
        Task {
            let saved = await Task.detached(priority: .utility) { storage.minutes(since: Date().addingTimeInterval(-86_400)) }.value
            minutes = saved + minutes
        }
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.asleep = true; self?.resetMeasurements() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.asleep = false; self?.quietUntil = Date().addingTimeInterval(15) }
            },
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flush(); self?.endIncident() }
            }
        ]
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        reconcile()
    }
    /// Một màn hình đang xem số liệu (trang Mạng, popover): đo mỗi giây thay vì mỗi hai giây.
    func watch() { watchers += 1; reconcile(); refreshPermission() }
    func unwatch() { watchers = max(0, watchers - 1); reconcile() }

    private var needsPing: Bool { watchers > 0 || background || showsPing || showsLoss }
    private func reconcile() {
        guard started else { return }
        if needsPing || showsSpeed {
            guard loop == nil else { return }
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    let begun = ContinuousClock.now
                    guard let interval = await self?.tick() else { return }
                    try? await Task.sleep(until: begun + .seconds(interval), tolerance: .milliseconds(200), clock: .continuous)
                }
            }
        } else {
            loop?.cancel(); loop = nil
            flush(); resetMeasurements()
        }
    }

    private func tick() async -> Double {
        let interval = watchers > 0 ? 1.0 : 2.0
        guard !asleep else { return interval }
        // Tiến trình bị treo lâu (máy ngủ mà không kịp báo): số liệu cũ không còn ý nghĩa.
        if let lastTick, Date().timeIntervalSince(lastTick) > 15 {
            resetMeasurements(); quietUntil = Date().addingTimeInterval(15)
        }
        lastTick = Date()

        let next = NetworkPath.current()
        if next != path { path = next; hops = nil; resetMeasurements() }
        guard let next else {
            if rate != NetworkRate() { rate = NetworkRate() }
            signal = nil; verdict = .offline
            return interval
        }
        readSpeed(next.interface)
        guard needsPing else { return interval }

        // Dò lại đường đi mỗi 10 phút, hoặc mỗi 30 giây khi lần trước chưa ra được Internet.
        let age = Date().timeIntervalSince(discoveredAt)
        if hops == nil || age > (hops?.complete == true ? 600 : 30) {
            let modem = modemAddress.isEmpty ? nil : modemAddress
            let found = await Task.detached(priority: .utility) { NetworkHops.discover(next, modem: modem) }.value
            guard !Task.isCancelled, path == next, !asleep else { return interval }
            discoveredAt = Date()
            // Đang đứt mạng thì giữ đường đi đã biết: dò lúc này không thấy được modem.
            if hops == nil || found.complete {
                if let hops, hops != found { resetMeasurements() }
                hops = found
            }
        }
        guard let hops else { return interval }
        let requests = hops.requests
        let (replies, signal) = await Task.detached(priority: .utility) {
            (Ping.send(requests), wifiSignal(next.interface))
        }.value
        guard !Task.isCancelled, path == next, self.hops == hops, !asleep, Date() >= quietUntil else { return interval }
        self.signal = signal
        record(replies.map { $0?.milliseconds }, hasMiddle: hops.middle != nil)
        return interval
    }

    private func readSpeed(_ interface: String) {
        guard let value = InterfaceCounters.read(interface) else { counters = nil; return }
        let now = Date()
        if let counters, let next = NetworkRate.between(counters.value, value, seconds: now.timeIntervalSince(counters.at)) {
            rate = next
            downHistory = Array((downHistory + [next.down]).suffix(30))
            minute?.received += Double(value.received - counters.value.received)
            minute?.uploaded += Double(value.sent - counters.value.sent)
        }
        counters = (value, now)
    }

    private func record(_ samples: [Double?], hasMiddle: Bool) {
        let now = Date()
        let second: Double?? = hasMiddle ? .some(samples[1]) : nil
        router.add(samples[0]); internet.add(samples[samples.count - 1])
        if let second { middle.add(second) }
        verdict = NetworkVerdict.diagnose(router: router, middle: hasMiddle ? middle : nil,
                                          middleIsProvider: hops?.middle?.isProvider ?? false,
                                          internet: internet, wifiSignal: signal)

        if minute?.contains(now) != true { flush(); minute = NetworkMinute(containing: now) }
        minute?.add(router: samples[0], middle: second, internet: samples[samples.count - 1])

        switch tracker.update(at: now, verdict: verdict, router: router, middle: hasMiddle ? middle : nil, internet: internet) {
        case .opened:
            guard let incident = tracker.current else { break }
            incidents = Array((incidents + [incident]).suffix(NetworkHistoryStore.incidentLimit))
            saveIncidents(); notify(incident)
        case .updated:
            guard let incident = tracker.current, incidents.last != incident else { break }
            replace(incident)
        case .closed(let incident): replace(incident); saveIncidents()
        case nil: break
        }
    }

    private func replace(_ incident: NetworkIncident) {
        if let index = incidents.lastIndex(where: { $0.id == incident.id }) { incidents[index] = incident }
    }
    /// Ghi phút vừa xong. Ổ đầy thì bỏ qua: lịch sử mạng chỉ là phụ.
    private func flush() {
        guard let done = minute else { return }
        minute = nil
        guard done.internet.sent > 0 else { return }
        minutes = Array((minutes + [done]).suffix(1440))
        try? storage.append(done)
        if tracker.current != nil { saveIncidents() }
    }
    private func saveIncidents() { try? storage.save(incidents) }
    private func endIncident() {
        if case .closed(let incident)? = tracker.close() { replace(incident); saveIncidents() }
    }
    private func resetMeasurements() {
        endIncident()
        router = PingWindow(); middle = PingWindow(); internet = PingWindow()
        counters = nil; verdict = .measuring
    }

    var ongoing: NetworkIncident? { tracker.current }

    // MARK: Cài đặt

    private static func stored(_ key: String, default value: Bool) -> Bool {
        // bool(forKey:) hiểu cả giá trị chữ khi truyền bằng tham số dòng lệnh (-menuBarNetworkPing YES).
        UserDefaults.standard.object(forKey: key) == nil ? value : UserDefaults.standard.bool(forKey: key)
    }
    private func save(_ value: Bool, _ key: String) { UserDefaults.standard.set(value, forKey: key); reconcile() }

    /// false khi chữ nhập vào không phải địa chỉ IPv4. Rỗng = quay về tự dò.
    @discardableResult func setModemAddress(_ text: String) -> Bool {
        let address = text.trimmingCharacters(in: .whitespaces)
        guard address.isEmpty || NetworkHops.isIPv4(address) else { return false }
        guard address != modemAddress else { return true }
        modemAddress = address
        UserDefaults.standard.set(address, forKey: Self.modemKey)
        hops = nil; resetMeasurements()
        return true
    }
    func clearHistory() {
        incidents = tracker.current.map { [$0] } ?? []
        minutes = []
        if !demo { try? storage.clear() }
    }

    // MARK: Thông báo

    func askNotifications() {
        guard started, notifies else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            Task { @MainActor in self.refreshPermission() }
        }
    }
    private func refreshPermission() {
        guard started else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let denied = settings.authorizationStatus == .denied
            Task { @MainActor in self.notificationsDenied = denied }
        }
    }
    private func notify(_ incident: NetworkIncident) {
        // Mạng chập chờn cả buổi: nhiều nhất một thông báo mỗi 10 phút, còn lại xem trong lịch sử.
        guard notifies, Date().timeIntervalSince(notifiedAt) > 600 else { return }
        notifiedAt = Date()
        let content = UNMutableNotificationContent()
        content.title = incident.verdict.title
        content.body = String(localized: "Mất gói \(lossText(incident.loss)) ra Internet.") + " " + incident.verdict.advice
        let center = UNUserNotificationCenter.current()
        // Chưa hỏi quyền bao giờ thì macOS hỏi ngay lúc này; đã trả lời rồi thì không hỏi lại.
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { center.add(UNNotificationRequest(identifier: "network-loss", content: content, trigger: nil)) }
        }
    }

    // MARK: Trình bày

    struct StageInfo: Identifiable {
        let id: String
        let title: String
        let address: String?
        let window: PingWindow
        /// Chặng im lặng trong khi Internet vẫn chạy: chặn ping, không phải mất gói.
        var silent: Bool { !window.answers && window.samples.count >= 5 }
        var pingText: String { window.median.map(milliseconds) ?? "—" }
        var lossText: String { window.samples.isEmpty || silent ? "—" : percentText(window.loss) }
        var isBad: Bool { window.answers && window.isLossy }
    }
    var middleTitle: String { hops?.middle?.isProvider == true ? String(localized: "Nhà mạng") : "Modem" }
    var stages: [StageInfo] {
        [StageInfo(id: "router", title: "Router", address: hops?.router ?? path?.router, window: router),
         StageInfo(id: "middle", title: middleTitle, address: hops?.middle?.address, window: middle),
         StageInfo(id: "internet", title: "Internet", address: hops?.internet, window: internet)]
    }
    /// "Wi‑Fi −52 dBm" hoặc "Mạng dây".
    var connectionText: String? {
        guard let path else { return nil }
        let link = signal.map { "Wi‑Fi \($0) dBm" } ?? String(localized: "Mạng dây")
        return path.vpn ? link + " · VPN" : link
    }

    /// Bản chữ để gửi nhà mạng: hiện trạng ba chặng và các đợt mất gói trong 7 ngày.
    var report: String {
        var lines = [String(localized: "Báo cáo mạng · \(Date().formatted(date: .abbreviated, time: .shortened))"),
                     String(localized: "Kết luận: \(verdict.title)")]
        if let connectionText { lines.append(String(localized: "Kết nối: \(connectionText)")) }
        lines += stages.map { stage in
            "\(stage.title)\(stage.address.map { " (\($0))" } ?? ""): \(stage.pingText), " + String(localized: "mất gói \(stage.lossText)")
        }
        let recent = incidents.filter { $0.end > Date().addingTimeInterval(-7 * 86_400) }.reversed()
        lines += ["", String(localized: "Các đợt mất gói trên 5% trong 7 ngày qua: \(recent.count)")]
        lines += recent.map { "\(incidentTime($0)) · \(incidentLoss($0)) · \($0.verdict.title)" }
        return lines.joined(separator: "\n")
    }
    /// Lưu số liệu từng phút của 7 ngày thành CSV. Trả về lỗi để giao diện hiện ra.
    func exportCSV() -> String? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "deep-clean-network-\(Date().formatted(.iso8601.year().month().day())).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let rows = demo ? minutes : storage.minutes(since: Date().addingTimeInterval(-7 * 86_400))
        do { try NetworkHistoryStore.csv(rows).write(to: url, atomically: true, encoding: .utf8); return nil }
        catch { return error.localizedDescription }
    }

    // MARK: Dữ liệu minh họa (--preview, --render-preview)

    private func loadDemo() {
        path = NetworkPath(interface: "en0", router: "192.168.1.1")
        hops = NetworkHops(router: "192.168.1.1", middle: .init(address: "192.168.100.1", isProvider: false), internet: "1.1.1.1")
        signal = -52; rate = NetworkRate(down: 12_400_000, up: 860_000)
        downHistory = (0..<30).map { 9_000_000 + 4_000_000 * sin(Double($0) / 3) }
        for index in 0..<60 {
            let wave = sin(Double(index))
            router.add(3 + wave); middle.add(5 + wave); internet.add(index % 6 == 1 ? nil : 18 + 4 * wave)
        }
        verdict = .diagnose(router: router, middle: middle, middleIsProvider: false, internet: internet, wifiSignal: signal)
        let now = Date()
        minutes = (0..<360).map { index in
            var item = NetworkMinute(containing: now.addingTimeInterval(Double(index - 360) * 60))
            let bad = (200..<214).contains(index) || index > 354
            for tick in 0..<30 {
                item.add(router: 3, middle: .some(5), internet: bad && tick % 5 == 0 ? nil : 18 + 6 * sin(Double(index) / 9) + (bad ? 40 : 0))
            }
            return item
        }
        incidents = [
            NetworkIncident(start: now.addingTimeInterval(-30 * 3600), end: now.addingTimeInterval(-30 * 3600 + 95), verdict: .weakWiFi, loss: 11.7, routerLoss: 10, middleLoss: 10),
            NetworkIncident(start: now.addingTimeInterval(-160 * 60), end: now.addingTimeInterval(-146 * 60), verdict: .beyondModem, loss: 20, routerLoss: 0, middleLoss: 0)
        ]
    }
}

// MARK: - Câu chữ dùng chung

/// "18 ms"; dưới 1 ms vẫn hiện một chữ số thập phân.
func milliseconds(_ value: Double) -> String {
    value.formatted(.number.grouping(.never).precision(.fractionLength(value < 1 ? 1 : 0))) + " ms"
}
/// "0%", "1,7%", "12%".
func lossText(_ percent: Double) -> String {
    percent.formatted(.number.precision(.fractionLength(percent > 0 && percent < 10 ? 1 : 0))) + "%"
}
func incidentTime(_ incident: NetworkIncident) -> String {
    let start = incident.start.formatted(.dateTime.day().month(.twoDigits).hour().minute())
    let seconds = max(1, Int(incident.end.timeIntervalSince(incident.start)))
    let length = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    return "\(start) · \(length)"
}
/// "Mất 20% · router 0% · modem 0%".
func incidentLoss(_ incident: NetworkIncident) -> String {
    var parts = [String(localized: "Mất gói \(lossText(incident.loss))")]
    if let loss = incident.routerLoss { parts.append("router \(lossText(loss))") }
    if let loss = incident.middleLoss { parts.append(String(localized: "chặng giữa \(lossText(loss))")) }
    return parts.joined(separator: " · ")
}

/// Bấm vào thông báo mở thẳng trang Mạng; app đang ở trước vẫn hiện banner.
private final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            AppSession.model.requestedSidebar = .network
            // Mở lại chính mình: SwiftUI dựng lại cửa sổ chính nếu nó đang đóng.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
        completionHandler()
    }
}
/// Tên khác cho `lossText(_:)`, dùng ở nơi tên đó đã là thuộc tính.
private func percentText(_ percent: Double) -> String { lossText(percent) }
