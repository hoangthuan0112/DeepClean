import SwiftUI
import PhotonixUI

// Cầu nối giữa Deep Clean và hệ thiết kế Photonix (repo photonix cạnh repo này).
// Toàn bộ giao diện dùng component Photonix; chỉ cửa sổ, menu ứng dụng và biểu tượng
// trên thanh menu (ảnh template của macOS) là của hệ thống.

extension View {
    /// Đưa token màu Photonix (sáng/tối theo giao diện hiện tại) vào cây view.
    ///
    /// Không dùng `phxTheme()`: trên macOS nó ép `.buttonStyle(.plain)`, một màu chữ cố định
    /// và ghim `colorScheme` — làm hỏng phím tắt ẩn, sheet và
    /// màu theo giao diện sáng/tối. Component Photonix chỉ cần `colorTokens`.
    func deepCleanTheme() -> some View { modifier(PhotonixTokens()) }

    /// Phím tắt cho một nút Photonix. `PhxButton` bọc một `Button` riêng nên
    /// `.keyboardShortcut` đặt bên ngoài không tới được; một nút ẩn cùng hành động
    /// giữ phím tắt và vẫn theo `.disabled` của view cha.
    func shortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command,
                  action: @escaping () -> Void) -> some View {
        background {
            Button("", action: action)
                .keyboardShortcut(key, modifiers: modifiers)
                .opacity(0).frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

private struct PhotonixTokens: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.environment(\.colorTokens, scheme == .dark ? ColorTokensDark() as ColorTokens : ColorTokensLight())
    }
}

/// Nhãn trạng thái nhỏ (Có thể tạo lại, Cần xem lại, Mới, Đang mở…).
struct StatusBadge: View {
    enum Tone { case neutral, warning, info, success, danger }
    let text: String
    var tone: Tone = .neutral
    var body: some View {
        PhxBadge(text, variant: .secondary, shape: .pill, color: color)
    }
    private var color: PhxBadgeColor {
        switch tone {
        case .neutral: return .gray
        case .warning: return .orange
        case .info: return .blue
        case .success: return .green
        case .danger: return .red
        }
    }
}

/// Số liệu lớn kèm chú thích, dùng trong thẻ widget và màn tổng quan.
struct Figure: View {
    let value: String
    var caption: String? = nil
    var variant: PhxTextVariant = .headlineMd
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PhxText(value, variant: variant).monospacedDigit()
            if let caption { PhxText(caption, variant: .bodyMd, color: .secondary) }
        }
    }
}

/// Thẻ widget theo Photonix: viền mảnh, tiêu đề có biểu tượng, nội dung tự do.
struct PhxWidgetCard<Content: View, Action: View>: View {
    let title: String
    let icon: PhxIcon
    @ViewBuilder var content: Content
    @ViewBuilder var action: Action
    @Environment(\.colorTokens) private var colors

    init(title: String, icon: PhxIcon, @ViewBuilder content: () -> Content,
         @ViewBuilder action: () -> Action = { EmptyView() }) {
        self.title = title; self.icon = icon
        self.content = content(); self.action = action()
    }

    var body: some View {
        PhxCard(variant: .outlined) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    PhxIconView(icon, size: 20, color: colors.foregroundNeutralSecondary)
                    PhxText(title, variant: .titleSm, color: .secondary)
                    Spacer(minLength: 8)
                    action
                }
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
        }
    }
}

/// Thanh dung lượng có màu theo ngưỡng. `PhxProgress` luôn tô màu trung tính,
/// còn đây cần đổi sang cam/đỏ khi ổ hoặc bộ nhớ sắp đầy, nên dựng từ token.
struct CapacityBar: View {
    let fraction: Double
    var warning: Double = 0.8
    var critical: Double = 0.9
    var height: CGFloat = 8
    @Environment(\.colorTokens) private var colors
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(colors.surfaceNeutralTertiary)
                Capsule().fill(fill)
                    .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
                    .animation(.easeInOut(duration: 0.4), value: fraction)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
    private var fill: Color {
        fraction >= critical ? colors.foregroundAccentRed
            : fraction >= warning ? colors.foregroundAccentOrange : colors.foregroundBrandPrimary
    }
}
