import XCTest
@testable import DeepCleanCore

/// Theo dõi mạng: gói ICMP, kết luận theo chặng, sự cố và lịch sử.
final class NetworkTests: XCTestCase {
    private func window(lost: Int, of total: Int = 60, ms: Double = 5) -> PingWindow {
        // Rải đều gói mất để không thành "đứt hẳn".
        PingWindow((0..<total).map { index in lost > 0 && index % max(1, total / lost) == 0 && index / max(1, total / lost) < lost ? nil : ms })
    }
    private func ipHeader(_ from: [UInt8]) -> [UInt8] { [0x45, 0, 0, 0, 0, 0, 0, 0, 64, 1, 0, 0] + from + [10, 0, 0, 2] }

    // MARK: ICMP

    func testEchoRequestChecksumVerifies() {
        let message = Ping.echoRequest(identifier: 0xBEEF, sequence: 3, payload: [1, 2, 3])
        XCTAssertEqual(Ping.checksum(message), 0)
    }
    func testParsesReplyAndIgnoresOtherPings() {
        let nonce: [UInt8] = [9, 8, 7, 6]
        var reply = Ping.echoRequest(identifier: 77, sequence: 2, payload: nonce)
        reply[0] = 0
        let packet = ipHeader([1, 1, 1, 1]) + reply
        let parsed = Ping.parse(packet, identifier: 77, payload: nonce)
        XCTAssertEqual(parsed?.from, "1.1.1.1"); XCTAssertEqual(parsed?.sequence, 2); XCTAssertEqual(parsed?.expired, false)
        XCTAssertNil(Ping.parse(packet, identifier: 78, payload: nonce))
        XCTAssertNil(Ping.parse(packet, identifier: 77, payload: [0, 0, 0, 0]))
        for length in 0..<packet.count { _ = Ping.parse(Array(packet[..<length]), identifier: 77, payload: nonce) }
    }
    func testParsesExpiredReplyFromMiddleHop() {
        let original = ipHeader([10, 0, 0, 2]) + Ping.echoRequest(identifier: 77, sequence: 1, payload: [])
        let packet = ipHeader([192, 168, 1, 1]) + [11, 0, 0, 0, 0, 0, 0, 0] + original
        let parsed = Ping.parse(packet, identifier: 77, payload: [])
        XCTAssertEqual(parsed?.from, "192.168.1.1"); XCTAssertEqual(parsed?.sequence, 1); XCTAssertEqual(parsed?.expired, true)
        for length in 0..<packet.count { XCTAssertNil(Ping.parse(Array(packet[..<length]), identifier: 77, payload: [])) }
    }

    // MARK: Dò chặng

    private func discover(second: String?, answering: Set<String>, vpn: Bool = false, modem: String? = nil) -> NetworkHops {
        NetworkHops.discover(NetworkPath(interface: "en0", router: "192.168.50.1", vpn: vpn), modem: modem) { requests in
            requests.map { request in
                if answering.contains(request.address), request.ttl == nil || HopsFixture.nearby.contains(request.address) {
                    return Ping.Reply(from: request.address, milliseconds: 1, expired: false)
                }
                return request.ttl == 2 ? second.map { Ping.Reply(from: $0, milliseconds: 1, expired: true) } : nil
            }
        }
    }
    private enum HopsFixture { static let nearby: Set<String> = ["192.168.1.1", "192.168.100.1"] }

    func testDiscoversModemProviderAndBridge() {
        XCTAssertEqual(discover(second: "192.168.1.1", answering: ["1.1.1.1", "192.168.1.1"]).middle,
                       .init(address: "192.168.1.1", isProvider: false))
        // Router quay số thẳng: chặng hai là địa chỉ công cộng của nhà mạng.
        XCTAssertEqual(discover(second: "203.0.113.7", answering: ["1.1.1.1", "203.0.113.7"]).middle,
                       .init(address: "203.0.113.7", isProvider: true))
        // CGNAT cũng là nhà mạng; không trả lời ping trực tiếp thì đo bằng TTL.
        XCTAssertEqual(discover(second: "100.64.0.1", answering: ["1.1.1.1"]).middle,
                       .init(address: "100.64.0.1", isProvider: true, onlyExpires: true))
        // Modem bridge vẫn mở trang quản trị ngay sau router.
        XCTAssertEqual(discover(second: "203.0.113.7", answering: ["1.1.1.1", "203.0.113.7", "192.168.100.1"]).middle,
                       .init(address: "192.168.100.1", isProvider: false))
        XCTAssertNil(discover(second: "10.8.0.1", answering: ["1.1.1.1"], vpn: true).middle)
        XCTAssertEqual(discover(second: "203.0.113.7", answering: ["1.1.1.1"], modem: "192.168.9.1").middle?.address, "192.168.9.1")
    }
    func testDiscoveryFallsBackAndFlagsIncomplete() {
        XCTAssertEqual(discover(second: nil, answering: ["8.8.8.8"]).internet, "8.8.8.8")
        let offline = discover(second: nil, answering: [])
        XCTAssertFalse(offline.complete); XCTAssertNil(offline.middle); XCTAssertEqual(offline.internet, "1.1.1.1")
        XCTAssertEqual(offline.requests.count, 2)
    }

    // MARK: Kết luận

    private func verdict(_ router: PingWindow, _ middle: PingWindow?, _ internet: PingWindow,
                         provider: Bool = false, wifi: Int? = -50) -> NetworkVerdict {
        .diagnose(router: router, middle: middle, middleIsProvider: provider, internet: internet, wifiSignal: wifi)
    }
    func testVerdictNamesTheFirstBrokenStage() {
        let ok = window(lost: 0), bad = window(lost: 12)
        XCTAssertEqual(verdict(ok, ok, ok), .good)
        XCTAssertEqual(verdict(bad, bad, bad), .weakWiFi)
        XCTAssertEqual(verdict(bad, bad, bad, wifi: nil), .router)
        XCTAssertEqual(verdict(ok, bad, bad), .line)
        XCTAssertEqual(verdict(ok, ok, bad), .beyondModem)
        XCTAssertEqual(verdict(ok, bad, bad, provider: true), .beyondModem)
        XCTAssertEqual(verdict(ok, ok, bad, provider: true), .provider)
        XCTAssertEqual(verdict(ok, nil, bad), .beyondRouter)
        // Router chỉ rớt nhẹ còn Internet rớt nặng: lỗi chính không ở Wi‑Fi.
        XCTAssertEqual(verdict(window(lost: 4), ok, window(lost: 30)), .beyondModem)
    }
    func testSilentHopsAreNotBlamed() {
        let ok = window(lost: 0), silent = PingWindow([Double?](repeating: nil, count: 60))
        XCTAssertEqual(verdict(silent, silent, ok), .good)
        XCTAssertEqual(verdict(silent, silent, window(lost: 12)), .unknownLoss)
        XCTAssertEqual(verdict(silent, ok, window(lost: 12)), .beyondModem)
        // Chặng giữa rớt ping vì ưu tiên thấp nhưng Internet vẫn tốt.
        XCTAssertEqual(verdict(ok, window(lost: 30), ok), .good)
    }
    func testVerdictOnSignalLatencyAndWarmup() {
        let ok = window(lost: 0)
        XCTAssertEqual(verdict(ok, ok, ok, wifi: -82), .weakWiFi)
        XCTAssertEqual(verdict(window(lost: 0, ms: 60), ok, ok), .weakWiFi)
        XCTAssertEqual(verdict(ok, ok, window(lost: 0, ms: 240)), .slow)
        XCTAssertEqual(verdict(ok, ok, PingWindow([5, nil])), .measuring)
        XCTAssertFalse(PingWindow([5, 5, 5, nil, 5, nil]).isLossy)
        XCTAssertFalse(window(lost: 3).isLossy, "Đúng 5% chưa phải là quá 5%")
        XCTAssertTrue(window(lost: 4).isLossy)
        XCTAssertTrue(PingWindow([5, 5] + [nil, nil, nil, nil, nil]).isDown)
    }

    // MARK: Sự cố và lịch sử

    func testIncidentOpensOnceKeepsPeakAndCloses() {
        var tracker = IncidentTracker()
        let start = Date(timeIntervalSince1970: 1_000), ok = window(lost: 0)
        XCTAssertNil(tracker.update(at: start, verdict: .good, router: ok, middle: ok, internet: ok))
        XCTAssertEqual(tracker.update(at: start, verdict: .weakWiFi, router: window(lost: 6), middle: nil, internet: window(lost: 6)), .opened)
        _ = tracker.update(at: start.addingTimeInterval(10), verdict: .beyondModem, router: ok, middle: ok, internet: window(lost: 30))
        // Quanh ngưỡng: vẫn là sự cố cũ.
        XCTAssertEqual(tracker.update(at: start.addingTimeInterval(20), verdict: .good, router: ok, middle: ok, internet: window(lost: 3)), .updated)
        guard case .closed(let incident)? = tracker.update(at: start.addingTimeInterval(30), verdict: .good, router: ok, middle: ok, internet: ok)
        else { return XCTFail("Sự cố phải đóng khi đã hồi phục") }
        XCTAssertEqual(incident.verdict, .beyondModem); XCTAssertEqual(incident.loss, 50); XCTAssertEqual(incident.routerLoss, 0)
        XCTAssertNil(tracker.close())
    }
    func testHistoryRoundTripPrunesAndSkipsBrokenLines() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NetworkHistoryStore(directory: root), now = Date(timeIntervalSince1970: 1_800_000_000)
        var old = NetworkMinute(containing: now.addingTimeInterval(-10 * 86_400)); old.add(router: 1, middle: .some(nil), internet: 2)
        var recent = NetworkMinute(containing: now); recent.add(router: 1, middle: nil, internet: nil); recent.add(router: 3, middle: nil, internet: 20)
        try store.append(old); try store.append(recent)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        XCTAssertEqual(files.count, 1, "Tệp quá 7 ngày phải bị xóa")
        let handle = try FileHandle(forWritingTo: store.directory.appendingPathComponent(files[0]))
        try handle.seekToEnd(); try handle.write(contentsOf: Data("{\"time\":".utf8)); try handle.close()
        XCTAssertEqual(store.minutes(since: now.addingTimeInterval(-3600), now: now), [recent])
        XCTAssertEqual(recent.internet.loss, 50); XCTAssertEqual(recent.router.average, 2); XCTAssertNil(recent.middle.loss)

        let incident = NetworkIncident(start: now, end: now, verdict: .provider, loss: 12)
        try store.save([incident]); XCTAssertEqual(store.incidents(), [incident])
        try store.clear(); XCTAssertEqual(store.incidents(), [])
    }
    func testCSVLeavesUnmeasuredStagesEmpty() {
        var minute = NetworkMinute(containing: Date(timeIntervalSince1970: 0))
        minute.add(router: 2, middle: nil, internet: nil)
        let lines = NetworkHistoryStore.csv([minute], timeZone: TimeZone(identifier: "UTC")!).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[1], "1970-01-01T00:00:00Z,100.0,,,,,0.0,2.0,0,0")
    }

    // MARK: Tốc độ

    func testRates() {
        let a = InterfaceCounters(received: 1000, sent: 500), b = InterfaceCounters(received: 5000, sent: 1500)
        XCTAssertEqual(NetworkRate.between(a, b, seconds: 2), NetworkRate(down: 2000, up: 500))
        XCTAssertNil(NetworkRate.between(b, a, seconds: 2)); XCTAssertNil(NetworkRate.between(a, b, seconds: 0))
        XCTAssertEqual(rateText(0), "0 KB/s"); XCTAssertEqual(rateText(12_000_000), "12 MB/s")
        XCTAssertEqual(rateText(999_700), rateText(1_000_000)); XCTAssertEqual(rateText(.nan), "0 KB/s")
    }
    func testReadsLoopbackCountersAndPing() {
        XCTAssertNotNil(InterfaceCounters.read("lo0")); XCTAssertNil(InterfaceCounters.read("khong-co"))
        let replies = Ping.send([.init("127.0.0.1"), .init("không phải địa chỉ")])
        XCTAssertEqual(replies[0]?.from, "127.0.0.1"); XCTAssertNil(replies[1])
    }
}
