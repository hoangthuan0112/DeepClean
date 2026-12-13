import AppKit
import DeepCleanCore

// Ngôn ngữ giao diện, dùng chung cho cả hai bản giao diện.
//
// Chuỗi gốc viết bằng tiếng Việt (CFBundleDevelopmentRegion = vi); bản tiếng Anh nằm
// trong Localizable.xcstrings của từng bản giao diện và của DeepCleanCore. Bản dịch
// được chọn một lần lúc khởi động, nên đổi ngôn ngữ cần mở lại app.
//
// App không ghi khoá AppleLanguages vào thiết lập. Mỗi lần mở, `prepare()` đặt nó vào
// miền tham số tạm (không lưu xuống đĩa) trước khi giao diện tra chuỗi nào, theo lựa
// chọn trong Cài đặt. Nhờ vậy "Theo hệ thống" luôn theo danh sách ngôn ngữ hiện tại của
// macOS, và máy không dùng tiếng Việt hay tiếng Anh thì hiện tiếng Anh, không phải
// tiếng Việt như mặc định của bundle.

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, vietnamese = "vi", english = "en"

    static let storageKey = "appLanguage"
    var id: String { rawValue }

    /// Tên ngôn ngữ viết bằng chính ngôn ngữ đó, để ai cũng tìm ra tiếng của mình.
    var title: String {
        switch self {
        case .system: return String(localized: "Theo hệ thống")
        case .vietnamese: return "Tiếng Việt"
        case .english: return "English"
        }
    }

    /// Lựa chọn đã lưu trong Cài đặt.
    static var selected: AppLanguage {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    /// Ngôn ngữ app đang hiển thị, chọn lúc khởi động.
    static var displayed: AppLanguage {
        Bundle.main.preferredLocalizations.first == english.rawValue ? .english : .vietnamese
    }

    /// Ngôn ngữ mà lựa chọn này hiển thị: với "Theo hệ thống" là ngôn ngữ đầu tiên trong
    /// danh sách của macOS mà app có bản dịch; không có thì tiếng Anh.
    var resolved: AppLanguage {
        guard self == .system else { return self }
        let codes = Self.systemLanguages.map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 }
        return codes.lazy.compactMap { AppLanguage(rawValue: $0) }.first { $0 != .system } ?? .english
    }

    /// Danh sách ngôn ngữ của macOS (Cài đặt hệ thống › Chung › Ngôn ngữ & Vùng), đọc thẳng
    /// từ miền toàn cục vì Locale.preferredLanguages của app đã bị `prepare()` ghi đè.
    private static var systemLanguages: [String] {
        UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
            ?? Locale.preferredLanguages
    }

    /// Lưu lựa chọn; có hiệu lực từ lần mở app kế tiếp.
    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }

    /// Lựa chọn đã lưu cần mở lại app mới có hiệu lực.
    static var needsRelaunch: Bool { selected.resolved != displayed }

    /// Gọi đầu tiên khi app khởi động, trước khi tra chuỗi nào: chọn bản dịch theo Cài đặt,
    /// rồi báo cho lõi để chuỗi của lõi cùng thứ tiếng với giao diện. Tham số dòng lệnh
    /// `-AppleLanguages (en)` (khi thử) vẫn được ưu tiên.
    static func prepare() {
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if arguments["AppleLanguages"] == nil {
            arguments["AppleLanguages"] = [selected.resolved.rawValue]
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        CoreLanguage.use(displayed.rawValue)
    }

    /// Thoát rồi mở lại chính bản app này. Nếu app từ chối thoát (đang dọn dẹp), lệnh
    /// mở lại chỉ đưa cửa sổ đang chạy lên trước, không mở thêm bản thứ hai.
    @MainActor static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "for _ in $(seq 50); do kill -0 \"$1\" 2>/dev/null || break; sleep 0.2; done; /usr/bin/open \"$2\"",
                          "relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do { try task.run() } catch { return }
        NSApp.terminate(nil)
    }
}
