import SwiftUI
import DeepCleanCore
import PhotonixUI

// Widget hệ thống dùng chung cho thanh menu và màn Smart Scan: Ổ đĩa, Bộ nhớ, Swap, Lần quét gần nhất.
// Dựng trên widget hero của Photonix (`PhxWidgetHero` trong `PhxWidgetContainer`): đĩa icon,
// tiêu đề, một con số lớn kèm đơn vị và micro-viz ở góc dưới phải. Số liệu và câu chữ chỉ nằm ở đây.

/// Bộ nhớ hiển thị theo cách Activity Monitor (1 GB = 1024 MB), bất kể cài đặt đơn vị ổ đĩa.
func memory(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .memory) }

/// Tách "39,44 GB" thành con số và đơn vị cho hình hero.
private func figure(_ text: String) -> (value: String, unit: String?) {
    guard let space = text.lastIndex(where: \.isWhitespace) else { return (text, nil) }
    return (String(text[..<space]), String(text[text.index(after: space)...]))
}

private func percent(_ fraction: Double) -> String { String(Int((min(max(fraction, 0), 1) * 100).rounded())) }

/// Khung hero theo hướng dẫn của Photonix: nền đặc, bo `xl`, góc squircle, cao đúng một ô lưới.
struct HeroWidget<Content: View>: View {
    var gridSize: PhxWidgetGridSize? = .medium
    @ViewBuilder let content: Content
    var body: some View {
        PhxWidgetContainer(appearance: .filled, radius: .xl, corner: .squircle, gridSize: gridSize) { content }
    }
}

// MARK: - Ổ đĩa

struct DiskWidget: View {
    let disk: DiskSpace?
    let health: DiskHealth?
    @Environment(\.colorTokens) private var colors

    var body: some View {
        HeroWidget {
            if let disk {
                PhxWidgetHero(title: disk.name, caption: caption(disk), value: percent(disk.usedFraction),
                              unit: "%", icon: .hardDriveOutline)
                    .badge { if let badge = badge(disk) { StatusBadge(text: badge.0, tone: badge.1) } }
                    .captionColor(health?.status == .failing ? .red : .secondary)
                    .visual {
                        PhxWidgetHeroChart(data: [Double(disk.total - disk.available), Double(disk.available)],
                                           type: .segments, color: tint(disk.usedFraction),
                                           label: "Dung lượng ổ đĩa", labels: ["Đã dùng", "Còn trống"],
                                           valueLabels: [bytes(disk.total - disk.available), bytes(disk.available)])
                    }
                    .help("Tổng \(disk.total > 0 ? bytes(disk.total) : "—") · sức khỏe ổ (SMART): \(health?.title ?? "đang kiểm tra")\((health?.model).map { " · \($0)" } ?? "").")
            } else {
                PhxWidgetHero(title: "Ổ đĩa", caption: "Không đọc được thông tin ổ đĩa", value: "—", icon: .hardDriveOutline)
            }
        }
    }

    private func caption(_ disk: DiskSpace) -> String {
        // Ngắn để vừa một dòng; tổng dung lượng và model ổ nằm trong tooltip của micro-viz/thẻ.
        health?.status == .failing ? "Ổ báo lỗi SMART · còn \(bytes(disk.available))" : "Còn trống \(bytes(disk.available))"
    }

    /// Badge nói về bản thân ổ đĩa (loại ổ, sức khỏe SMART) — mức đầy đã có ở con số lớn và micro-viz.
    /// macOS không cho đọc nhiệt độ ổ bằng API công khai, nên dùng trạng thái SMART thay cho nhiệt độ.
    private func badge(_ disk: DiskSpace) -> (String, StatusBadge.Tone)? {
        let kind = health?.solidState == false ? "HDD" : "SSD"
        switch health?.status {
        case .failing: return ("\(kind) sắp hỏng", .danger)
        case .verified: return ("\(kind) tốt", .success)
        case .unsupported, .unknown:
            return disk.usedFraction >= 0.9 ? ("Sắp đầy", .danger)
                : disk.usedFraction >= 0.8 ? ("Gần đầy", .warning) : (kind, .neutral)
        case nil: return nil
        }
    }

    private func tint(_ fraction: Double) -> Color {
        fraction >= 0.9 ? colors.foregroundAccentRed : fraction >= 0.8 ? colors.foregroundAccentOrange : colors.foregroundBrandPrimary
    }
}

// MARK: - Bộ nhớ

struct MemoryWidget: View {
    let snapshot: SystemSnapshot
    /// Các mẫu mức dùng RAM gần đây (0…1), vẽ thành đường ở góc dưới phải.
    var history: [Double] = []

    var body: some View {
        let s = snapshot
        let pressure: (String, StatusBadge.Tone) = s.pressure >= 4 ? ("Áp lực cao", .danger)
            : s.pressure >= 2 ? ("Áp lực vừa", .warning) : ("Áp lực thấp", .success)
        // Chưa đủ mẫu thì vẽ đường phẳng ở mức hiện tại, để thẻ luôn có biểu đồ.
        let series = history.count >= 2 ? history : [s.memoryFraction, s.memoryFraction]
        HeroWidget {
            PhxWidgetHero(title: "Bộ nhớ",
                          caption: "\(memory(s.memoryUsed)) / \(memory(s.memoryTotal)) · Nén \(memory(s.compressed))",
                          value: percent(s.memoryFraction), unit: "%", icon: .ramOutline)
                .badge { StatusBadge(text: pressure.0, tone: pressure.1) }
                .visual {
                    PhxWidgetHeroChart(data: series, type: .line, label: "Mức dùng RAM gần đây",
                                       valueLabels: series.map { "\(percent($0))%" })
                }
        }
        .help("RAM đang dùng gồm bộ nhớ ứng dụng, wired và phần đã nén.")
    }
}

// MARK: - Ô hero nhỏ có biểu đồ (thanh menu)

/// Ô hero `small` của Photonix có đường biểu đồ. Ô một ô lưới không đủ chỗ cho dòng phụ cùng
/// biểu đồ, nên chỉ có icon, tiêu đề, biểu đồ và con số; chi tiết nằm trong tooltip.
///
/// Hero tự đặt biểu đồ cạnh con số khi vừa, đưa lên trên khi số (kèm badge) không còn chỗ cạnh nó.
struct SmallHeroTile: View {
    let title: String
    let value: String
    var unit: String?
    let icon: PhxIcon
    let history: [Double]
    let current: Double
    var valueLabel: (Double) -> String
    var help: String
    /// Badge cạnh con số (mức áp lực/mức swap).
    var badge: (String, StatusBadge.Tone)? = nil

    var body: some View {
        // Chưa đủ mẫu thì vẽ đường phẳng ở mức hiện tại.
        let series = history.count >= 2 ? history : [current, current]
        HeroWidget(gridSize: .small) {
            let hero = PhxWidgetHero(title: title, value: value, unit: unit, icon: icon, heroSize: .small)
                .visual(width: .wide) {
                    PhxWidgetHeroChart(data: series, type: .line, label: "\(title) gần đây",
                                       valueLabels: series.map(valueLabel))
                }
            if let badge { hero.badge { StatusBadge(text: badge.0, tone: badge.1) } } else { hero }
        }
        .help(help)
    }

    /// Bộ nhớ: mức dùng RAM gần đây.
    static func ram(_ s: SystemSnapshot, history: [Double]) -> SmallHeroTile {
        let pressure = s.pressure >= 4 ? "Áp lực cao" : s.pressure >= 2 ? "Áp lực vừa" : "Áp lực thấp"
        let tone: StatusBadge.Tone = s.pressure >= 4 ? .danger : s.pressure >= 2 ? .warning : .success
        let level = s.pressure >= 4 ? "Cao" : s.pressure >= 2 ? "Vừa" : "Thấp"
        return SmallHeroTile(title: "Bộ nhớ", value: percent(s.memoryFraction), unit: "%", icon: .ramOutline,
                             history: history, current: s.memoryFraction, valueLabel: { "\(percent($0))%" },
                             help: "\(pressure) · \(memory(s.memoryUsed)) / \(memory(s.memoryTotal)), đã nén \(memory(s.compressed)).",
                             badge: (level, tone))
    }

    /// Swap: dung lượng swap đã dùng gần đây. macOS tự nới tổng swap, nên mức được tính so với RAM.
    static func swap(_ s: SystemSnapshot, history: [Double]) -> SmallHeroTile {
        let used = figure(memory(s.swapUsed))
        return SmallHeroTile(title: "Swap", value: s.swapTotal > 0 ? used.value : "0",
                             unit: s.swapTotal > 0 ? used.unit : "GB", icon: .swapOutline,
                             history: history, current: Double(s.swapUsed), valueLabel: { memory(Int64($0)) },
                             help: s.swapTotal > 0
                                 ? "Đã cấp \(memory(s.swapTotal)) · \(percent(s.swapFraction))% so với RAM. Swap là phần RAM macOS tạm ghi ra ổ đĩa khi thiếu bộ nhớ."
                                 : "Chưa ghi bộ nhớ ra ổ đĩa.")
    }
}

// MARK: - Lần quét gần nhất

struct LastScanWidget: View {
    let history: [ScanResult]
    let busy: Bool
    let open: () -> Void

    var body: some View {
        HeroWidget {
            if let last = history.last {
                let total = figure(bytes(last.total))
                let recent = Array(history.suffix(8))
                PhxWidgetHero(title: "Lần quét gần nhất",
                              caption: "\(last.items.count) mục · \(last.date.formatted(.dateTime.day().month(.twoDigits).hour().minute()))",
                              value: total.value, unit: total.unit, icon: .historyOutline,
                              actionLabel: "Xem kết quả quét", onAction: busy ? nil : open)
                    .visual {
                        if recent.count >= 2 {
                            PhxWidgetHeroChart(data: recent.map { Double($0.total) }, type: .bar,
                                               label: "Dung lượng tìm thấy qua các lần quét",
                                               labels: recent.map { $0.date.formatted(date: .abbreviated, time: .omitted) },
                                               valueLabels: recent.map { bytes($0.total) })
                        }
                    }
            } else {
                PhxWidgetHero(title: "Lần quét gần nhất", caption: "Chưa quét lần nào", value: "—", icon: .historyOutline)
            }
        }
    }
}
