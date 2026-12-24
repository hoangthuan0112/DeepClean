import Foundation
import Darwin
import CoreWLAN
import SystemConfiguration

// Đọc trạng thái mạng: bộ đếm byte của card mạng, đường ra Internet và ping ICMP.
// Không cần quyền quản trị: macOS cho mở socket ICMP dạng SOCK_DGRAM.

/// Số byte đã nhận/gửi của một card mạng, lấy từ bộ đếm 64-bit của kernel.
public struct InterfaceCounters: Sendable, Equatable {
    public let received: UInt64
    public let sent: UInt64
    public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }

    public static func read(_ interface: String) -> InterfaceCounters? {
        let index = if_nametoindex(interface)
        guard index > 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            var offset = 0
            // Mọi bản tin bắt đầu bằng độ dài (2 byte), phiên bản, loại.
            while offset + 4 <= length {
                let size = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size > 0, offset + size <= length else { return nil }
                if Int32(raw[offset + 3]) == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if UInt32(message.ifm_index) == index {
                        return InterfaceCounters(received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
                    }
                }
                offset += size
            }
            return nil
        }
    }
}

/// Tốc độ hiện tại, byte mỗi giây.
public struct NetworkRate: Sendable, Equatable {
    public var down: Double
    public var up: Double
    public init(down: Double = 0, up: Double = 0) { self.down = down; self.up = up }
    /// Bộ đếm lùi (card mạng vừa khởi động lại) hoặc chưa trôi qua thời gian: không tính được.
    public static func between(_ old: InterfaceCounters, _ new: InterfaceCounters, seconds: Double) -> NetworkRate? {
        guard seconds > 0, new.received >= old.received, new.sent >= old.sent else { return nil }
        return NetworkRate(down: Double(new.received - old.received) / seconds, up: Double(new.sent - old.sent) / seconds)
    }
}

/// "12 MB/s", "1,4 MB/s", "0 KB/s": ngắn để đứng được trên thanh menu.
public func rateText(_ bytesPerSecond: Double) -> String {
    var amount = max(0, bytesPerSecond.isFinite ? bytesPerSecond : 0) / 1000, index = 0
    let units = ["KB/s", "MB/s", "GB/s"]
    while amount.rounded() >= 1000, index < units.count - 1 { amount /= 1000; index += 1 }
    let digits = index > 0 && (amount * 10).rounded() / 10 < 10 ? 1 : 0
    return amount.formatted(.number.grouping(.never).precision(.fractionLength(digits))) + " " + units[index]
}

/// Đường ra mạng hiện tại: card mạng vật lý và router của nó.
public struct NetworkPath: Sendable, Equatable {
    public let interface: String
    public let router: String
    /// Kết nối chính đang đi qua VPN; `interface` vẫn là card vật lý bên dưới.
    public let vpn: Bool
    public init(interface: String, router: String, vpn: Bool = false) {
        self.interface = interface; self.router = router; self.vpn = vpn
    }

    public static func current() -> NetworkPath? {
        guard let store = SCDynamicStoreCreate(nil, "DeepClean" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        let primary = global["PrimaryInterface"] as? String ?? ""
        if primary.hasPrefix("en"), let router = global["Router"] as? String {
            return NetworkPath(interface: primary, router: router)
        }
        // VPN đang giữ đường mặc định: tìm card vật lý có router ở bên dưới.
        let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String] ?? []
        for key in keys.sorted() {
            guard let service = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let interface = service["InterfaceName"] as? String, interface.hasPrefix("en"),
                  let router = service["Router"] as? String else { continue }
            return NetworkPath(interface: interface, router: router, vpn: true)
        }
        return nil
    }
}

/// Cường độ sóng Wi‑Fi (dBm, càng gần 0 càng mạnh); nil khi card đó không phải Wi‑Fi hoặc đang tắt.
public func wifiSignal(_ interface: String) -> Int? {
    guard let wifi = CWWiFiClient.shared().interface(withName: interface) else { return nil }
    let value = wifi.rssiValue()
    return value < 0 ? value : nil
}

// MARK: - ICMP

public enum Ping {
    public struct Request: Sendable {
        public let address: String
        /// Giới hạn số chặng: gói dừng ở chặng thứ `ttl` và chặng đó báo lại địa chỉ của nó.
        public let ttl: Int?
        public init(_ address: String, ttl: Int? = nil) { self.address = address; self.ttl = ttl }
    }
    public struct Reply: Sendable, Equatable {
        public let from: String
        /// Thời gian đi về, mili giây.
        public let milliseconds: Double
        /// Trả lời đến từ một chặng giữa đường (hết TTL), không phải từ đích.
        public let expired: Bool
    }

    /// Gửi cùng lúc mọi gói rồi đợi trả lời. Gọi ngoài main actor. nil = không có trả lời.
    public static func send(_ requests: [Request], timeout: TimeInterval = 1) -> [Reply?] {
        var replies = [Reply?](repeating: nil, count: requests.count)
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard descriptor >= 0 else { return replies }
        defer { close(descriptor) }

        let identifier = UInt16.random(in: 1...UInt16.max)
        let nonce = (0..<16).map { _ in UInt8.random(in: 0...255) }
        var sentAt = [UInt64](repeating: 0, count: requests.count)
        var waiting = Set<Int>()
        for (index, request) in requests.enumerated() {
            var target = sockaddr_in()
            target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            target.sin_family = sa_family_t(AF_INET)
            guard inet_pton(AF_INET, request.address, &target.sin_addr) == 1 else { continue }
            var ttl = Int32(request.ttl ?? 64)
            setsockopt(descriptor, IPPROTO_IP, IP_TTL, &ttl, socklen_t(MemoryLayout<Int32>.size))
            let message = echoRequest(identifier: identifier, sequence: UInt16(index), payload: nonce)
            sentAt[index] = DispatchTime.now().uptimeNanoseconds
            let sent = withUnsafePointer(to: &target) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(descriptor, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if sent == message.count { waiting.insert(index) }
        }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var buffer = [UInt8](repeating: 0, count: 1500)
        while !waiting.isEmpty {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&event, 1, Int32((deadline - now) / 1_000_000) + 1)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { break }
            let count = recv(descriptor, &buffer, buffer.count, 0)
            let received = DispatchTime.now().uptimeNanoseconds
            guard count > 0 else { break }
            guard let answer = parse(Array(buffer[..<count]), identifier: identifier, payload: nonce),
                  waiting.contains(answer.sequence) else { continue }
            waiting.remove(answer.sequence)
            // Hết TTL ngoài dự kiến nghĩa là gói không tới đích: tính là mất.
            if answer.expired && requests[answer.sequence].ttl == nil { continue }
            replies[answer.sequence] = Reply(from: answer.from,
                                             milliseconds: Double(received - sentAt[answer.sequence]) / 1_000_000,
                                             expired: answer.expired)
        }
        return replies
    }

    static func echoRequest(identifier: UInt16, sequence: UInt16, payload: [UInt8]) -> [UInt8] {
        var message: [UInt8] = [8, 0, 0, 0, UInt8(identifier >> 8), UInt8(identifier & 0xff),
                                UInt8(sequence >> 8), UInt8(sequence & 0xff)] + payload
        let sum = checksum(message)
        message[2] = UInt8(sum >> 8); message[3] = UInt8(sum & 0xff)
        return message
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            sum += UInt32(bytes[index]) << 8 | (index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0)
        }
        while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
        return ~UInt16(sum)
    }

    /// Đọc một gói IP chứa trả lời ICMP. nil khi không phải trả lời cho lượt ping này:
    /// kernel đưa cho socket cả trả lời của những chương trình ping khác.
    static func parse(_ packet: [UInt8], identifier: UInt16, payload: [UInt8]) -> (from: String, sequence: Int, expired: Bool)? {
        func headerLength(at start: Int) -> Int? {
            guard packet.count >= start + 20, packet[start] >> 4 == 4 else { return nil }
            let length = Int(packet[start] & 0x0f) * 4
            return length >= 20 ? length : nil
        }
        func word(_ index: Int) -> UInt16 { UInt16(packet[index]) << 8 | UInt16(packet[index + 1]) }
        guard let outer = headerLength(at: 0), packet.count >= outer + 8 else { return nil }
        let from = packet[12..<16].map(String.init).joined(separator: ".")
        switch packet[outer] {
        case 0:
            guard word(outer + 4) == identifier, Array(packet[(outer + 8)...]) == payload else { return nil }
            return (from, Int(word(outer + 6)), false)
        case 11:
            // Trả lời "hết TTL" kèm lại phần đầu của gói gốc.
            let inner = outer + 8
            guard let length = headerLength(at: inner), packet.count >= inner + length + 8,
                  packet[inner + length] == 8, word(inner + length + 4) == identifier else { return nil }
            return (from, Int(word(inner + length + 6)), true)
        default: return nil
        }
    }
}

// MARK: - Ba chặng

/// Các địa chỉ được ping: router, chặng ngay sau router và một máy chủ ngoài Internet.
public struct NetworkHops: Sendable, Equatable {
    public struct Middle: Sendable, Equatable {
        public let address: String
        /// Không có modem riêng để ping (router tự quay số, hoặc modem ở chế độ bridge):
        /// chặng này là nút đầu tiên của nhà mạng.
        public let isProvider: Bool
        /// Không trả lời ping trực tiếp, chỉ báo khi gói hết TTL ở nó.
        public let onlyExpires: Bool
        public init(address: String, isProvider: Bool, onlyExpires: Bool = false) {
            self.address = address; self.isProvider = isProvider; self.onlyExpires = onlyExpires
        }
    }
    public let router: String
    public let middle: Middle?
    public let internet: String
    /// Không máy chủ nào trả lời lúc dò: cần dò lại khi có mạng.
    public let complete: Bool
    public init(router: String, middle: Middle?, internet: String, complete: Bool = true) {
        self.router = router; self.middle = middle; self.internet = internet; self.complete = complete
    }

    static let servers = ["1.1.1.1", "8.8.8.8", "9.9.9.9"]
    /// Địa chỉ quản trị thường gặp của modem ở chế độ bridge.
    static let modems = ["192.168.1.1", "192.168.100.1", "192.168.0.1"]

    /// Dò đường đi thật. Gọi ngoài main actor; mất tối đa vài giây khi mạng hỏng.
    public static func discover(_ path: NetworkPath, modem: String? = nil,
                                ping: ([Ping.Request]) -> [Ping.Reply?] = { Ping.send($0) }) -> NetworkHops {
        let answers = ping(servers.map { Ping.Request($0) })
        let index = answers.firstIndex { $0 != nil }
        let server = servers[index ?? 0]
        var middle: Middle?
        if let modem, isIPv4(modem) {
            middle = Middle(address: modem, isProvider: false)
        } else if !path.vpn {
            // Gói chỉ được đi hai chặng: chặng thứ hai tự khai địa chỉ của nó.
            let expired = ping([Ping.Request](repeating: Ping.Request(server, ttl: 2), count: 3)).compactMap { $0 }.first { $0.expired }
            if let second = expired?.from, second != path.router {
                let bridged = isPrivate(second) ? nil
                    : ping(modems.filter { $0 != path.router }.map { Ping.Request($0, ttl: 2) }).compactMap { $0 }.first { !$0.expired }
                let address = bridged?.from ?? second
                let direct = ping([Ping.Request](repeating: Ping.Request(address), count: 3)).contains { $0 != nil }
                middle = Middle(address: address, isProvider: bridged == nil && !isPrivate(second), onlyExpires: !direct)
            }
        }
        return NetworkHops(router: path.router, middle: middle, internet: server, complete: index != nil)
    }

    /// Các gói của một lượt đo, theo thứ tự router, (chặng giữa), Internet.
    public var requests: [Ping.Request] {
        let second = middle.map { [$0.onlyExpires ? Ping.Request(internet, ttl: 2) : Ping.Request($0.address)] } ?? []
        return [Ping.Request(router)] + second + [Ping.Request(internet)]
    }

    public static func isIPv4(_ text: String) -> Bool { var address = in_addr(); return inet_pton(AF_INET, text, &address) == 1 }
    /// Dải địa chỉ mạng nội bộ (RFC 1918). 100.64/10 là CGNAT của nhà mạng nên không tính.
    static func isPrivate(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
    }
}
