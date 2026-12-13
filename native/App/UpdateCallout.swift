import Combine
import Foundation

/// Báo bản cập nhật đã tải bằng một bong bóng trỏ vào biểu tượng trên thanh menu,
/// để người dùng biết mà không phải mở menu: Sparkle tải ở chế độ nền và Deep
/// Clean hiếm khi thoát, nên bản cập nhật sẽ nằm chờ mà không ai thấy.
///
/// Mỗi phiên bản chỉ báo một lần (`shownKey`); sau đó menu vẫn giữ dòng
/// "Khởi động lại để cập nhật". Phần này chỉ quyết định khi nào báo và báo gì;
/// mỗi bản tự vẽ bong bóng bằng `UpdateCalloutPresenter` trong thư mục giao diện
/// của nó (bản Photonix dùng `PhxSpotlightPanel` của PhotonixUI).
@MainActor
final class UpdateCallout {
    static let shared = UpdateCallout()

    static let shownKey = "DCUpdateCalloutShownVersion"

    static var title: String { String(localized: "Có bản cập nhật mới") }
    static func message(_ version: String) -> String {
        String(localized: "Deep Clean \(version) đã tải xong. Cài xong, app sẽ tự mở lại.")
    }
    static var laterLabel: String { String(localized: "Để sau") }
    static var restartLabel: String { String(localized: "Cập nhật ngay") }

    private var readyVersion: AnyCancellable?

    /// Bắt đầu theo dõi bản cập nhật đã tải. Gọi một lần, lúc mở app. Cũng là lúc
    /// AppUpdater (và Sparkle) khởi động, thay vì đợi tới lần đầu mở menu.
    func start() {
        guard readyVersion == nil else { return }
        readyVersion = AppUpdater.shared.$readyVersion
            .compactMap { $0 }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { version in Self.show(version) }
    }

    private static func show(_ version: String) {
        guard UserDefaults.standard.string(forKey: shownKey) != version else { return }
        UserDefaults.standard.set(version, forKey: shownKey)
        // Bong bóng tự đóng khi bấm một nút hoặc khi mở menu của app.
        UpdateCalloutPresenter.present(version: version) {
            AppUpdater.shared.installAndRelaunch()
        }
    }
}
