import SwiftUI
import DeepCleanCore
import PhotonixUI

// Ba widget hệ thống dùng chung cho thanh menu (cỡ `compact`) và màn Smart Scan (cỡ `hero`):
// Ổ đĩa, Bộ nhớ & Swap, Lần quét gần nhất. Số liệu, ngưỡng màu và câu chữ chỉ nằm ở đây.

enum WidgetSize { case compact, hero }

/// Bộ nhớ hiển thị theo cách Activity Monitor (1 GB = 1024 MB), bất kể cài đặt đơn vị ổ đĩa.
func memory(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .memory) }

/// Khung thẻ: nền đặc trong popover thanh menu, viền mảnh trên trang chính.
struct WidgetCard<Content: View>: View {
    let size: WidgetSize
    @ViewBuilder let content: Content

    var body: some View {
        PhxCard(variant: size == .compact ? .filled : .outlined) {
            content
                .padding(size == .compact ? 12 : 16)
                .frame(maxWidth: .infinity, maxHeight: size == .hero ? .infinity : nil, alignment: .topLeading)
        }
    }
}

// MARK: - Ổ đĩa

struct DiskWidget: View {
    let disk: DiskSpace?
    let health: DiskHealth?
    var size: WidgetSize = .compact
    @Environment(\.colorTokens) private var colors

    var body: some View {
        WidgetCard(size: size) {
            VStack(alignment: .leading, spacing: 10) {
                if let disk {
                    Metric(title: disk.name, symbol: .hardDriveOutline,
                           value: disk.usedFraction.formatted(.percent.precision(.fractionLength(0))),
                           leadingDetail: "Còn trống \(bytes(disk.available))",
                           trailingDetail: "Tổng \(bytes(disk.total))",
                           fraction: disk.usedFraction, warn: 0.8, critical: 0.9, size: size)
                } else {
                    PhxText("Không đọc được thông tin ổ đĩa.", variant: .bodySm, color: .secondary)
                }
                if size == .hero { Spacer(minLength: 0) }
                PhxDivider()
                healthRow
            }
        }
    }

    private var healthRow: some View {
        HStack(spacing: 6) {
            PhxIconView(icon, size: 14,
                        color: health?.status == .verified ? colors.foregroundAccentGreen
                            : health?.status == .failing ? colors.foregroundAccentRed : colors.foregroundNeutralSecondary)
            PhxText("Sức khỏe ổ:", variant: .bodySm, color: .secondary)
            PhxText(health?.title ?? "Đang kiểm tra…", variant: .labelMd)
            Spacer(minLength: 6)
            if let model = health?.model {
                PhxText(model, variant: .bodySm, color: .secondary, truncate: true)
            }
        }
        .help("Trạng thái SMART do macOS theo dõi (diskutil). \"Tốt\" nghĩa là ổ không báo lỗi phần cứng.")
    }

    private var icon: PhxIcon {
        switch health?.status {
        case .verified: return .shieldCheckOutline
        case .failing: return .alertCircleOutline
        case .unsupported, .unknown: return .informationOutline
        case nil: return .clockInOutline
        }
    }
}

// MARK: - Bộ nhớ & Swap

struct MemoryWidget: View {
    let snapshot: SystemSnapshot
    var size: WidgetSize = .compact

    var body: some View {
        let s = snapshot
        let pressure: (String, StatusBadge.Tone) = s.pressure >= 4 ? ("Áp lực cao", .danger)
            : s.pressure >= 2 ? ("Áp lực vừa", .warning) : ("Áp lực thấp", .success)
        WidgetCard(size: size) {
            VStack(alignment: .leading, spacing: 10) {
                Metric(title: "Bộ nhớ", symbol: .ramOutline,
                       value: s.memoryFraction.formatted(.percent.precision(.fractionLength(0))),
                       leadingDetail: "\(memory(s.memoryUsed)) / \(memory(s.memoryTotal))",
                       trailingDetail: "Nén \(memory(s.compressed))",
                       fraction: s.memoryFraction, warn: 0.85, critical: 0.95, badge: pressure, size: size)
                if size == .hero { Spacer(minLength: 0) }
                PhxDivider()
                Metric(title: "Swap", symbol: .swapOutline,
                       value: s.swapTotal > 0 ? memory(s.swapUsed) : "Không dùng",
                       leadingDetail: s.swapTotal > 0
                           ? "\(s.swapFraction.formatted(.percent.precision(.fractionLength(0)))) so với RAM"
                           : "Chưa ghi bộ nhớ ra ổ đĩa",
                       trailingDetail: s.swapTotal > 0 ? "Đã cấp \(memory(s.swapTotal))" : "",
                       fraction: s.swapFraction, warn: 0.25, critical: 0.5, size: size)
            }
        }
    }
}

// MARK: - Lần quét gần nhất

struct LastScanWidget: View {
    let last: ScanResult?
    let busy: Bool
    let open: () -> Void
    var size: WidgetSize = .compact
    @Environment(\.colorTokens) private var colors

    var body: some View {
        WidgetCard(size: size) {
            if size == .compact { compact } else { hero }
        }
    }

    private var badge: some View {
        PhxIconView(.historyOutline, size: 16, color: colors.foregroundNeutralSecondary)
            .frame(width: 26, height: 26)
            .background(colors.surfaceNeutralTertiary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var compact: some View {
        HStack(spacing: 10) {
            badge
            VStack(alignment: .leading, spacing: 1) {
                PhxText("Lần quét gần nhất", variant: .bodySm, color: .secondary)
                PhxText(last.map { "\(bytes($0.total)) · \($0.items.count) mục" } ?? "Chưa quét lần nào", variant: .titleSm)
                    .monospacedDigit()
            }
            Spacer()
            if last != nil {
                PhxButton("Xem", variant: .secondary, size: .xsmall, action: open).disabled(busy)
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                PhxIconView(.historyOutline, size: 20, color: colors.foregroundBrandPrimary)
                PhxText("Lần quét gần nhất", variant: .titleSm, truncate: true)
            }
            if let last {
                PhxText(bytes(last.total), variant: .headlineMd).monospacedDigit()
                PhxText("\(last.items.count) mục · \(last.date.formatted(date: .abbreviated, time: .shortened))",
                        variant: .bodySm, color: .secondary)
                Spacer(minLength: 0)
                PhxButton("Xem kết quả", variant: .secondary, size: .small, trailingIcon: .chevronRightSmallOutline, action: open)
                    .disabled(busy)
            } else {
                PhxText("Chưa quét lần nào", variant: .titleMd)
                PhxText("Kết quả mỗi lần quét được lưu trên máy để so sánh trong Lịch sử quét.",
                        variant: .bodySm, color: .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Một chỉ số

/// Tiêu đề, giá trị, thanh mức dùng (cam/đỏ theo ngưỡng) và dòng chi tiết.
private struct Metric: View {
    let title: String
    let symbol: PhxIcon
    let value: String
    let leadingDetail: String
    var trailingDetail: String = ""
    let fraction: Double
    let warn: Double
    let critical: Double
    var badge: (String, StatusBadge.Tone)? = nil
    var size: WidgetSize = .compact
    @Environment(\.colorTokens) private var colors

    var body: some View {
        let hero = size == .hero
        VStack(alignment: .leading, spacing: hero ? 8 : 6) {
            HStack(spacing: 6) {
                PhxIconView(symbol, size: hero ? 20 : 16, color: fraction >= critical ? colors.foregroundAccentRed
                            : fraction >= warn ? colors.foregroundAccentOrange : colors.foregroundBrandPrimary)
                PhxText(title, variant: hero ? .titleSm : .labelLg, truncate: true)
                if let badge { StatusBadge(text: badge.0, tone: badge.1) }
                Spacer(minLength: 6)
                PhxText(value, variant: hero ? .headlineSm : .titleSm, color: fraction >= critical ? .red : .primary)
                    .monospacedDigit()
            }
            CapacityBar(fraction: fraction, warning: warn, critical: critical, height: hero ? 8 : 6)
            HStack {
                PhxText(leadingDetail, variant: .bodySm, color: .secondary, truncate: true)
                Spacer(minLength: 6)
                if !trailingDetail.isEmpty {
                    PhxText(trailingDetail, variant: .bodySm, color: .secondary, truncate: true)
                }
            }
            .monospacedDigit()
        }
    }
}
