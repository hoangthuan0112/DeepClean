import SwiftUI
import AppKit
import DeepCleanCore

/// Theo dõi ổ gắn ngoài cho khối "Ổ gắn ngoài" trên thanh menu. Dùng chung cho bản native và
/// bản Photonix; mỗi bản tự vẽ giao diện.
@MainActor
final class ExternalDrivesMonitor: ObservableObject {
    @Published private(set) var volumes: [ExternalVolume] = []
    @Published private(set) var ejecting: Set<String> = []
    @Published var ejectError: String?
    /// Ổ vừa đẩy ra không được, để giao diện đánh dấu đúng thẻ của nó.
    @Published private(set) var failedID: String?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    /// Chỉ chạy khi popover đang mở. Cắm / rút / đổi tên ổ thì cập nhật ngay;
    /// dung lượng trống làm mới theo nhịp 3 giây như các số liệu khác.
    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }

    func refresh() {
        #if DEV_BUILD
        if Self.mockEnabled { return refreshMock() }
        #endif
        Task {
            let value = await Task.detached(priority: .utility) { ExternalVolumes.read() }.value
            if value != volumes { volumes = value }
        }
    }

    func reveal(_ volume: ExternalVolume) {
        NSWorkspace.shared.activateFileViewerSelecting([volume.url])
    }

    /// Đẩy ổ ra. Chạy nền vì hệ thống có thể chờ vài giây khi ổ còn đang được dùng.
    func eject(_ volume: ExternalVolume) {
        guard !ejecting.contains(volume.id) else { return }
        ejecting.insert(volume.id)
        ejectError = nil
        failedID = nil
        #if DEV_BUILD
        if Self.mockEnabled { return ejectMock(volume) }
        #endif
        let url = volume.url
        Task {
            let failure: String? = await Task.detached(priority: .userInitiated) {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: url); return nil }
                catch { return error.localizedDescription }
            }.value
            ejecting.remove(volume.id)
            if let failure { ejectError = String(localized: "Không đẩy được “\(volume.name)”: \(failure)"); failedID = volume.id }
            refresh()
        }
    }
}

#if DEV_BUILD
// Dữ liệu giả để xem giao diện khi không có ổ thật, chỉ có ở bản Dev. Bật / tắt:
//   defaults write dev.deepclean.macos.dev MockExternalDrives -bool YES
//   defaults delete dev.deepclean.macos.dev MockExternalDrives
extension ExternalDrivesMonitor {
    static var mockEnabled: Bool { UserDefaults.standard.bool(forKey: "MockExternalDrives") }
    private static var mockEjected: Set<String> = []
    private static let gb: Int64 = 1_000_000_000

    static let mockVolumes: [ExternalVolume] = [
        ExternalVolume(url: URL(fileURLWithPath: "/Volumes/Backup"), name: "Backup", total: 2_000 * gb,
                       available: 140 * gb, format: "APFS", fileSystem: "apfs", connection: "Thunderbolt"),
        ExternalVolume(url: URL(fileURLWithPath: "/Volumes/CARD"), name: "CARD", total: 64 * gb,
                       available: 10 * gb, format: "ExFAT", fileSystem: "exfat", connection: "Secure Digital", readOnly: true),
        ExternalVolume(url: URL(fileURLWithPath: "/Volumes/Samsung T7"), name: "Samsung T7", total: 1_000 * gb,
                       available: 380 * gb, format: "APFS", fileSystem: "apfs", connection: "USB"),
    ]

    private func refreshMock() {
        let value = Self.mockVolumes.filter { !Self.mockEjected.contains($0.id) }
        if value != volumes { volumes = value }
    }

    private static var mockBusyShown = false

    /// "Backup" lần bấm đầu giả lập ổ đang được dùng để xem dòng báo lỗi, bấm lại thì đẩy được;
    /// các ổ khác đẩy ra sau 1 giây.
    private func ejectMock(_ volume: ExternalVolume) {
        Task {
            try? await Task.sleep(for: .seconds(1))
            ejecting.remove(volume.id)
            if volume.name == "Backup", !Self.mockBusyShown {
                Self.mockBusyShown = true
                ejectError = String(localized: "Không đẩy được “\(volume.name)”: ổ đang được một ứng dụng khác sử dụng.")
                failedID = volume.id
            } else {
                Self.mockEjected.insert(volume.id)
            }
            refreshMock()
        }
    }
}
#endif

extension ExternalVolume {
    /// Dòng phụ: cổng kết nối, định dạng, chỉ đọc.
    var detail: String {
        [connection, shortFormat, readOnly ? String(localized: "Chỉ đọc") : nil].compactMap { $0 }.joined(separator: " · ")
    }
    var isSDCard: Bool { connection == "Secure Digital" }
}
