import AppKit
import Combine
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

/// Tự cập nhật qua Sparkle, cho bản phát hành ngoài App Store.
///
/// Chỉ bản Photonix phát hành mới liên kết Sparkle (PhotonixEdition/project.yml).
/// Bản native mã nguồn mở và bản Dev không liên kết, nên ở đó `isAvailable` là
/// false và mọi dòng cập nhật trong Cài đặt tự ẩn đi.
///
/// Nguồn cập nhật là tệp `appcast.xml` đính kèm release mới nhất trên GitHub
/// (`SUFeedURL`); mỗi bản tải về được kiểm bằng khoá công khai EdDSA trong
/// `SUPublicEDKey`. Cả hai do scripts/release.sh ghi ra.
///
/// Bản cập nhật tải sẵn ở chế độ nền (`SUAutomaticallyUpdate`). Sparkle sẽ cài
/// lúc thoát app, nhưng Deep Clean thường nằm im trên thanh menu, nên khi tải
/// xong menu và Cài đặt hiện dòng "Khởi động lại để cập nhật" (`readyVersion`),
/// UpdateCallout trỏ bong bóng vào biểu tượng trên thanh menu, và
/// `installAndRelaunch()` cài ngay.
@MainActor
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    /// Tự kiểm tra cập nhật 12 giờ một lần (`SUScheduledCheckInterval`).
    @Published private(set) var automaticallyChecks = false
    /// Máy này có nhận cả bản beta không (`DCBetaFeedURL`) — thiết lập riêng của app.
    @Published private(set) var receivesBetas = UserDefaults.standard.bool(forKey: AppUpdater.betaKey)
    /// Phiên bản đã tải xong và đang chờ cài.
    @Published private(set) var readyVersion: String?

    private static let betaKey = "DCReceiveBetaUpdates"

    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController?
    private var installNow: (() -> Void)?
    #endif

    private override init() {
        super.init()
        #if canImport(Sparkle)
        // Không có khoá công khai thì Sparkle từ chối mọi bản cập nhật. Bản build
        // trước lần phát hành đầu tiên (chưa có khoá) tắt hẳn updater thay vì
        // báo lỗi; chuỗi còn nguyên "$(" nghĩa là biến build chưa được đặt.
        let key = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String) ?? ""
        guard !key.isEmpty, !key.hasPrefix("$(") else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self,
                                                      userDriverDelegate: nil)
        self.controller = controller
        // Khi Info.plist có SUEnableAutomaticChecks, Sparkle không lấy
        // SUAutomaticallyUpdate làm mặc định mà mở cửa sổ hỏi. Bật tải nền cho
        // tới khi người dùng tự chọn khác.
        if UserDefaults.standard.object(forKey: "SUAutomaticallyUpdate") == nil {
            controller.updater.automaticallyDownloadsUpdates = true
        }
        automaticallyChecks = controller.updater.automaticallyChecksForUpdates
        #endif
        #if DEV_BUILD
        simulateDownloadedUpdate()
        #endif
    }

    #if DEV_BUILD
    /// Bản Dev không có Sparkle. Muốn thử luồng cập nhật trong đó:
    ///   defaults write dev.deepclean.macos.dev DCSimulateUpdate 9.9.9
    /// Vài giây sau khi mở app, phiên bản đó được coi như đã tải xong; "Cập nhật
    /// ngay" mở lại app như thể đã cài, và việc giả lập kết thúc.
    private static let simulateKey = "DCSimulateUpdate"

    private static var simulating: Bool {
        UserDefaults.standard.string(forKey: simulateKey) != nil
    }

    private func simulateDownloadedUpdate() {
        guard let version = UserDefaults.standard.string(forKey: Self.simulateKey) else { return }
        UserDefaults.standard.removeObject(forKey: UpdateCallout.shownKey)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.readyVersion = version
        }
    }

    private func finishSimulatedUpdate() {
        UserDefaults.standard.removeObject(forKey: Self.simulateKey)
        readyVersion = nil
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApplication.shared.terminate(nil)
    }
    #endif

    /// Bản build này có tự cập nhật được không.
    var isAvailable: Bool {
        #if DEV_BUILD
        if Self.simulating { return true }
        #endif
        #if canImport(Sparkle)
        return controller != nil
        #else
        return false
        #endif
    }

    /// Kiểm tra ngay và hiện cửa sổ kết quả của Sparkle.
    func checkForUpdates() {
        #if canImport(Sparkle)
        controller?.checkForUpdates(nil)
        #endif
    }

    func setAutomaticallyChecks(_ enabled: Bool) {
        #if canImport(Sparkle)
        controller?.updater.automaticallyChecksForUpdates = enabled
        automaticallyChecks = controller?.updater.automaticallyChecksForUpdates ?? false
        #endif
    }

    /// Bản build này có kênh beta để chuyển sang không.
    var offersBetas: Bool {
        isAvailable && Self.betaFeedURL != nil
    }

    /// Bật/tắt kênh beta. Bật thì kiểm tra ngay ở chế độ nền. Tắt thì vẫn giữ bản
    /// beta đang cài cho tới khi có bản phát hành build cao hơn: Sparkle không
    /// bao giờ cài lùi.
    func setReceivesBetas(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.betaKey)
        receivesBetas = enabled
        #if canImport(Sparkle)
        if enabled { controller?.updater.checkForUpdatesInBackground() }
        #endif
    }

    /// Appcast của kênh beta: release.sh luôn đặt bản mới nhất ở đó, beta hay
    /// phát hành, nên người thử nghiệm cũng nhận bản phát hành không qua beta.
    private static var betaFeedURL: String? {
        let url = Bundle.main.object(forInfoDictionaryKey: "DCBetaFeedURL") as? String
        guard let url, !url.isEmpty, !url.hasPrefix("$(") else { return nil }
        return url
    }

    /// Cài bản đã tải và mở lại app.
    func installAndRelaunch() {
        #if DEV_BUILD
        if Self.simulating { return finishSimulatedUpdate() }
        #endif
        #if canImport(Sparkle)
        guard let installNow else { return }
        self.installNow = nil
        installNow()
        #endif
    }
}

#if canImport(Sparkle)
extension AppUpdater: SPUUpdaterDelegate {
    /// Trả về nguồn beta khi kênh beta đang bật; nil thì Sparkle dùng `SUFeedURL`.
    func feedURLString(for updater: SPUUpdater) -> String? {
        receivesBetas ? Self.betaFeedURL : nil
    }

    /// Sparkle đã tải xong một bản ở chế độ nền và định cài lúc thoát app. Giữ lại
    /// khối cài của nó, và trả về true, để người dùng cài được ngay.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        installNow = immediateInstallHandler
        readyVersion = item.displayVersionString
        return true
    }
}
#endif
