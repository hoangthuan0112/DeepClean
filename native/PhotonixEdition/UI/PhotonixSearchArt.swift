import AppKit

/// Icon kính lúp của Photonix cho status item trên thanh menu.
///
/// Lấy thẳng icon trong `PhotonixIcons.xcassets` của PhotonixUI (`SearchOutline`
/// / `SearchFilled`) — chính bộ icon mà `PhxIconView` dùng khắp app. Asset được
/// đánh dấu `template-rendering-intent: template` và giữ vector, nên chỉ cần bật
/// `isTemplate` là macOS tự đảo màu theo thanh menu sáng/tối và khi menu đang mở.
///
/// Không dùng minh hoạ duotone (`PhxIllustrationView(.search)`) ở đây: nó là ảnh
/// raster nhiều màu với nét nhạt dần, đặt lên thanh menu sẽ mờ và không đảo màu
/// được. Minh hoạ ấy là logo trong app và app icon; icon này là bản cùng hình
/// dành cho cỡ nhỏ.
enum PhotonixSearchArt {
    /// Resource bundle của PhotonixUI nằm trong app bundle khi build bằng SPM/Xcode.
    private static let photonixBundle: Bundle? = Bundle.main
        .url(forResource: "PhotonixUI_PhotonixUI", withExtension: "bundle")
        .flatMap(Bundle.init(url:))

    /// `filled` dùng khi đang quét — thay cho cặp glyph SF cũ.
    static func menuBarImage(pointSize: CGFloat = 16, filled: Bool = false) -> NSImage {
        let name = filled ? "SearchFilled" : "SearchOutline"
        // Không có bundle (chạy từ test harness chẳng hạn) thì vẫn phải có icon.
        let image = photonixBundle?.image(forResource: name)
            ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: pointSize, height: pointSize))
        image.size = NSSize(width: pointSize, height: pointSize)
        image.isTemplate = true
        return image
    }
}
