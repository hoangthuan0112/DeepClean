import SwiftUI
import AppKit
import DeepCleanCore

// Giải phóng RAM và thu hồi swap, dùng chung cho cả hai bản giao diện (trang Bộ nhớ và thanh menu).
// Lõi (đọc tiến trình, chạy purge) ở DeepCleanCore/MemoryReclaim.swift.

@MainActor
final class MemoryModel: ObservableObject {
    enum Activity: Equatable { case purging, quitting }

    /// Kết quả lần giải phóng gần nhất, hiện dưới dạng thông báo trên trang.
    struct Notice: Equatable, Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        var isError = false
    }

    @Published private(set) var snapshot = SystemSnapshot.read()
    /// Ứng dụng đang mở, chiếm nhiều bộ nhớ nhất trước.
    @Published private(set) var consumers: [MemoryConsumer] = []
    @Published var selected: Set<String> = []
    @Published private(set) var activity: Activity?
    @Published var notice: Notice?
    @Published private(set) var loading = false
    /// Kết quả ngắn của lần giải phóng gần nhất cho nút nhanh trên widget ("Giảm 1,2 GB"); tự ẩn sau 10 giây.
    @Published private(set) var quickResult: String?
    /// `quickResult` là một lỗi: tô màu cảnh báo thay vì xanh.
    @Published private(set) var quickResultFailed = false
    private var quickResultTask: Task<Void, Never>?
    /// Mở lại các app vừa thoát: phần lớn trình duyệt và trình soạn thảo khôi phục cửa sổ cũ.
    @AppStorage("memoryReopenApps") var reopen = true

    private var timer: Timer?
    private var watchers = 0

    var working: Bool { activity != nil }
    var chosen: [MemoryConsumer] { consumers.filter { selected.contains($0.id) } }
    var chosenFootprint: Int64 { chosen.reduce(0) { $0 + $1.footprint } }

    /// Làm mới mỗi 3 giây khi có ít nhất một màn hình đang xem (trang Bộ nhớ, popover thanh menu).
    func start() {
        watchers += 1
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
    func stop() {
        watchers = max(0, watchers - 1)
        if watchers == 0 { timer?.invalidate(); timer = nil }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        let apps = Self.runningApps()
        Task {
            let (snapshot, processes) = await Task.detached(priority: .utility) {
                (SystemSnapshot.read(), MemoryReclaim.readProcesses())
            }.value
            self.snapshot = snapshot
            consumers = MemoryReclaim.consumers(apps: apps, processes: processes)
            // App đã đóng thì bỏ khỏi lựa chọn.
            selected.formIntersection(consumers.map(\.id))
            loading = false
        }
    }

    /// Ứng dụng có cửa sổ mà người dùng thoát được. Bỏ Finder (macOS mở lại ngay) và chính Deep Clean.
    private static func runningApps() -> [RunningAppRef] {
        let own = Bundle.main.bundleURL.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  let path = app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path,
                  path != own, app.bundleIdentifier != "com.apple.finder" else { return nil }
            return RunningAppRef(pid: app.processIdentifier, bundlePath: path,
                                 name: app.localizedName ?? (path as NSString).lastPathComponent,
                                 bundleID: app.bundleIdentifier)
        }
    }

    func icon(for consumer: MemoryConsumer) -> NSImage {
        NSWorkspace.shared.icon(forFile: consumer.id)
    }

    // MARK: Giải phóng RAM

    /// Xả bộ nhớ đệm đĩa bằng `purge` (hỏi mật khẩu quản trị), rồi báo RAM và swap thay đổi bao nhiêu.
    func freeMemory() {
        guard activity == nil else { return }
        activity = .purging
        notice = nil
        let before = SystemSnapshot.read()
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { MemoryPurge.run() }.value
            switch outcome {
            case .done:
                // Đợi một nhịp để macOS cập nhật thống kê bộ nhớ.
                try? await Task.sleep(for: .seconds(1))
                let after = SystemSnapshot.read()
                let report = MemoryReclaimReport(before: before, after: after)
                notice = Self.notice(title: String(localized: "Đã xả bộ nhớ đệm"), report: report)
                showQuickResult(report.memoryFreed > 0 ? String(localized: "Đã giải phóng \(memory(report.memoryFreed))") : String(localized: "RAM đã gọn, không còn gì để xả"))
            case .cancelled:
                break
            case .failed(let message):
                notice = Notice(title: String(localized: "Không giải phóng được RAM"), detail: message, isError: true)
                showQuickResult(String(localized: "Không giải phóng được RAM"), failed: true)
            }
            activity = nil
            refresh()
        }
    }

    private func showQuickResult(_ text: String, failed: Bool = false) {
        quickResult = text
        quickResultFailed = failed
        quickResultTask?.cancel()
        quickResultTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.quickResult = nil
        }
    }

    // MARK: Thu hồi swap

    /// Thoát êm các app đã chọn: RAM, phần nén và phần swap của chúng được trả lại ngay.
    /// Không buộc đóng: app còn tài liệu chưa lưu sẽ hỏi người dùng và được giữ nguyên.
    func quitSelected() {
        let targets = chosen
        guard activity == nil, !targets.isEmpty else { return }
        activity = .quitting
        notice = nil
        let before = SystemSnapshot.read()
        let reopen = reopen
        Task {
            let running = targets.compactMap { NSRunningApplication(processIdentifier: $0.pid) }
            for app in running { _ = app.terminate() }
            let deadline = Date().addingTimeInterval(10)
            while running.contains(where: { !$0.isTerminated }), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
            }
            let stillOpen = targets.filter { target in running.contains { $0.processIdentifier == target.pid && !$0.isTerminated } }
            // Chỉ tính app chính tay Deep Clean thoát: app đã tự đóng trước đó không được mở lại.
            let closed = targets.filter { target in running.contains { $0.processIdentifier == target.pid && $0.isTerminated } }
            if reopen {
                for app in closed {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = false
                    _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.id), configuration: configuration)
                }
            }
            // macOS cần một lúc để thu lại trang swap của tiến trình vừa thoát.
            try? await Task.sleep(for: .seconds(2))
            let report = MemoryReclaimReport(before: before, after: SystemSnapshot.read())
            selected.subtract(closed.map(\.id))
            if closed.isEmpty {
                notice = Notice(title: String(localized: "Chưa thoát được ứng dụng nào"),
                                detail: String(localized: "Các ứng dụng có thể đang hỏi lưu tài liệu. Hãy xử lý trong cửa sổ của chúng rồi thử lại."),
                                isError: true)
            } else {
                var result = Self.notice(title: reopen ? String(localized: "Đã khởi động lại \(closed.count) ứng dụng") : String(localized: "Đã thoát \(closed.count) ứng dụng"),
                                         report: report)
                if !stillOpen.isEmpty {
                    result = Notice(title: result.title,
                                    detail: result.detail + " " + String(localized: "Còn mở: \(stillOpen.map(\.name).joined(separator: ", ")) (có thể đang hỏi lưu tài liệu)."))
                }
                notice = result
            }
            activity = nil
            refresh()
        }
    }

    private static func notice(title: String, report: MemoryReclaimReport) -> Notice {
        let ram = report.memoryFreed > 0 ? String(localized: "RAM đang dùng giảm \(memory(report.memoryFreed))") : String(localized: "RAM đang dùng không đổi")
        let swap = report.swapFreed > 0 ? String(localized: "swap giảm \(memory(report.swapFreed))") : String(localized: "swap không đổi")
        var detail = ram + ", " + swap + "."
        if report.swapFreed <= 0 {
            detail += " " + String(localized: "Swap thường giảm dần trong vài phút khi macOS đọc lại các trang đã ghi ra ổ đĩa.")
        }
        return Notice(title: title, detail: detail)
    }
}

/// Bộ nhớ hiển thị theo cách Activity Monitor (1 GB = 1024 MB).
func memory(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .memory) }
