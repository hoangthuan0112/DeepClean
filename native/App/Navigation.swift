import SwiftUI
import DeepCleanCore

// Điều hướng dùng chung cho cả hai bản giao diện: shell (DeepCleanApp) cần
// SidebarItem cho phím tắt ⌘1…⌘6, nên nó không được phụ thuộc bản nào.

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case smartScan, applications, memory, network, history, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .smartScan: return "Smart Scan"
        case .applications: return String(localized: "Ứng dụng")
        case .memory: return String(localized: "Bộ nhớ")
        case .network: return String(localized: "Mạng")
        case .history: return String(localized: "Lịch sử quét")
        case .settings: return String(localized: "Cài đặt")
        }
    }
    /// Icon SF Symbols cho bản native; bản Photonix có icon riêng của nó.
    var systemImage: String {
        switch self {
        case .smartScan: return "sparkle.magnifyingglass"
        case .applications: return "square.grid.2x2"
        case .memory: return "memorychip"
        case .network: return "network"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

/// Trang con của Smart Scan: danh sách kết quả theo phạm vi (nil = mọi phạm vi).
enum ScanRoute: Hashable {
    case results(Scope?)
}


struct SidebarSelectionKey: FocusedValueKey { typealias Value = Binding<SidebarItem?> }
extension FocusedValues {
    var sidebarSelection: Binding<SidebarItem?>? {
        get { self[SidebarSelectionKey.self] }
        set { self[SidebarSelectionKey.self] = newValue }
    }
}

