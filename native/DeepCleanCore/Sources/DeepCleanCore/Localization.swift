import Foundation

// Chuỗi giao diện của lõi viết bằng tiếng Việt (ngôn ngữ gốc của mã nguồn) và được
// dịch qua bảng trong Resources: Localizable cho chuỗi trong mã, Rules cho mô tả
// trong rules.json.
//
// Lõi không tự đoán ngôn ngữ theo máy: app báo cho nó ngôn ngữ đang hiển thị qua
// `CoreLanguage.use(_:)`, nên giao diện và lõi luôn cùng một thứ tiếng. Khi chưa
// được báo (kể cả lúc chạy test), lõi trả chuỗi gốc tiếng Việt.

public enum CoreLanguage {
    /// Thư mục .lproj của ngôn ngữ đang dùng; nil = tiếng Việt gốc.
    nonisolated(unsafe) private(set) static var bundle: Bundle?

    /// Dùng bản dịch `code` (vd "en"). nil, "vi" hoặc ngôn ngữ chưa có bản dịch: tiếng Việt.
    public static func use(_ code: String?) {
        bundle = code.flatMap { $0 == "vi" ? nil : Bundle.module.path(forResource: $0, ofType: "lproj") }
                     .flatMap(Bundle.init(path:))
    }
}

/// Chuỗi trong mã của lõi. Literal truyền vào đây được Xcode trích vào bảng Localizable.
func localized(_ value: String.LocalizationValue) -> String {
    if let bundle = CoreLanguage.bundle { return String(localized: value, bundle: bundle) }
    // Bảng không tồn tại: Foundation trả lại chính chuỗi gốc, đã điền tham số.
    return String(localized: value, table: "Source", bundle: .module)
}

/// Chuỗi đọc từ rules.json (tiêu đề, mô tả, hướng dẫn, lý do bỏ qua).
func localizedRule(_ text: String) -> String {
    CoreLanguage.bundle?.localizedString(forKey: text, value: text, table: "Rules") ?? text
}
