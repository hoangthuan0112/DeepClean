import SwiftUI
import ServiceManagement
import DeepCleanCore

// Trang Cài đặt: Form kiểu macOS, mỗi nhóm một Section.

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("appearanceMode") private var appearance: AppAppearance = .system
    @AppStorage(AppModel.reopenLastKey) private var reopenLast = false
    @AppStorage(binarySizesKey) private var binarySizes = false
    @AppStorage(AppModel.bounceKey) private var bounce = true
    @AppStorage(AppModel.deepScanKey) private var deepScan = false
    @AppStorage(AppModel.scanPromptFoldersKey) private var scanPromptFolders = false
    @AppStorage(AppModel.historyLimitKey) private var historyLimit = HistoryStore.defaultLimit
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    @State private var confirmClear = false
    @State private var language = AppLanguage.selected
    @State private var askRelaunch = false
    @ObservedObject private var updater = AppUpdater.shared

    var body: some View {
        Page("Cài đặt") {
            Form {
                Section("Chung") {
                    Picker(selection: Binding(get: { language }, set: { changeLanguage(to: $0) })) {
                        ForEach(AppLanguage.allCases) { Text(verbatim: $0.title).tag($0) }
                    } label: {
                        Text("Ngôn ngữ")
                        if AppLanguage.needsRelaunch {
                            Text("Mở lại Deep Clean để dùng \(language.resolved.title).")
                        }
                    }
                    if AppLanguage.needsRelaunch {
                        LabeledContent {
                            Button("Khởi động lại") { AppLanguage.relaunch() }.disabled(model.busy)
                        } label: { EmptyView() }
                    }
                    Toggle(isOn: Binding(get: { launchAtLogin },
                                         set: { launchAtLogin = $0; setLaunchAtLogin($0) })) {
                        Text("Mở cùng macOS")
                        Text("Tự động chạy Deep Clean trên thanh menu khi đăng nhập.")
                    }
                    Picker(selection: $appearance) {
                        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                    } label: {
                        Text("Giao diện")
                        Text(appearance.description)
                    }
                    Picker("Khi mở Deep Clean", selection: $reopenLast) {
                        Text("Màn hình bắt đầu").tag(false)
                        Text("Kết quả quét gần nhất").tag(true)
                    }
                    Picker(selection: $binarySizes) {
                        Text("Thập phân — như Finder").tag(false)
                        Text("Nhị phân — 1 GB = 1024 MB").tag(true)
                    } label: {
                        Text("Đơn vị dung lượng")
                        Text("Finder và Cài đặt hệ thống dùng thập phân (1 GB = 1000 MB).")
                    }
                }

                Section {
                    LabeledContent("Thanh menu", value: String(localized: "Luôn hiển thị"))
                    NetworkMenuBarToggles(network: AppSession.network)
                    Toggle(isOn: $bounce) {
                        Text("Nảy biểu tượng trên Dock khi quét xong")
                        Text("Chỉ khi bạn đang dùng ứng dụng khác.")
                    }
                } header: {
                    Text("Thanh menu & thông báo")
                } footer: {
                    Text("Đóng cửa sổ chính sẽ ẩn ứng dụng khỏi Dock và tiếp tục giữ biểu tượng trên thanh menu.")
                        .font(.callout).foregroundStyle(.secondary)
                }

                NetworkSettingsSection(network: AppSession.network)

                Section("Quét") {
                    Toggle(isOn: $deepScan) {
                        Text("Quét chuyên sâu")
                        Text("Thêm vị trí ngoài home ($TMPDIR, cache và bản sao ứng dụng trong /var/folders, bộ cài macOS) và cache của app sandbox. macOS có thể hỏi quyền truy cập dữ liệu ứng dụng khác.")
                    }
                    Toggle(isOn: $scanPromptFolders) {
                        Text("Quét cả Desktop, Documents và Downloads")
                        Text("Nơi thường để dự án. macOS sẽ hỏi quyền truy cập ở lần quét đầu tiên.")
                    }
                }

                Section {
                    Picker("Giữ lại", selection: $historyLimit) {
                        ForEach([10, 30, 100], id: \.self) { Text("\($0) lượt quét gần nhất").tag($0) }
                    }
                    LabeledContent("Đã lưu") {
                        HStack {
                            Text("\(model.history.count) lượt").foregroundStyle(.secondary)
                            Button("Xóa lịch sử…") { confirmClear = true }
                                .disabled(model.history.isEmpty || model.busy)
                        }
                    }
                    LabeledContent("Dữ liệu ứng dụng") {
                        Button("Hiện trong Finder") { model.reveal(model.storage.directory.path) }
                    }
                } header: {
                    Text("Lịch sử & dữ liệu")
                } footer: {
                    Text("Lịch sử quét, script dọn dẹp và nhật ký gỡ cài đặt chỉ lưu trên máy này, trong Application Support › \(AppModel.storageDirectory.lastPathComponent).")
                        .font(.callout).foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("Phiên bản", value: Self.appVersion)
                    LabeledContent("macOS", value: Self.systemVersion)
                    // Chỉ bản phát hành ngoài App Store mới liên kết Sparkle
                    // (App/AppUpdater.swift); bản native dựng từ mã nguồn không
                    // có nên cả nhóm này tự ẩn.
                    if updater.isAvailable {
                        if let ready = updater.readyVersion {
                            Button("Khởi động lại để cập nhật") { updater.installAndRelaunch() }
                            Text("Đã tải xong Deep Clean \(ready).")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Toggle("Tự động kiểm tra cập nhật", isOn: Binding(
                            get: { updater.automaticallyChecks },
                            set: { updater.setAutomaticallyChecks($0) }))
                        if updater.offersBetas {
                            Toggle("Nhận bản beta", isOn: Binding(
                                get: { updater.receivesBetas },
                                set: { updater.setReceivesBetas($0) }))
                        }
                        Button("Kiểm tra cập nhật") { updater.checkForUpdates() }
                    }
                    LabeledContent("Thông tin phiên bản") {
                        Button("Sao chép") {
                            copy("Deep Clean \(Self.appVersion) · macOS \(Self.systemVersion)")
                        }
                    }
                    LabeledContent("Tác giả") {
                        Link("Hoang Thuan", destination: Self.authorURL)
                    }
                    LabeledContent("Mã nguồn") {
                        Link("GitHub", destination: Self.sourceURL)
                    }
                } header: {
                    Text("Về Deep Clean")
                } footer: {
                    Text("Kèm theo dòng phiên bản này khi báo lỗi để biết đang chạy bản build nào.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .onAppear { launchAtLogin = (SMAppService.mainApp.status == .enabled) }
            .alert("Không thể cập nhật mục đăng nhập", isPresented: Binding(get: { loginItemError != nil },
                                                                           set: { if !$0 { loginItemError = nil } })) {
                Button("Mở Cài đặt hệ thống") { SMAppService.openSystemSettingsLoginItems() }
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(loginItemError ?? "")
            }
            .alert("Khởi động lại để đổi ngôn ngữ?", isPresented: $askRelaunch) {
                Button("Khởi động lại") { AppLanguage.relaunch() }
                Button("Để sau", role: .cancel) {}
            } message: {
                Text("Deep Clean sẽ đóng rồi mở lại bằng \(language.resolved.title).")
            }
            .confirmationDialog("Xóa toàn bộ lịch sử quét?", isPresented: $confirmClear) {
                Button("Xóa lịch sử", role: .destructive) { model.clearHistory() }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("\(model.history.count) lượt quét sẽ bị xóa khỏi máy này và không thể khôi phục. Dữ liệu trên ổ đĩa không bị ảnh hưởng.")
            }
        }
    }

    static let authorURL = URL(string: "https://www.hoangthuan.space/")!
    /// Repo công khai: lõi và bản giao diện native (bản Photonix ở repo riêng).
    static let sourceURL = URL(string: "https://github.com/hoangthuan0112/DeepClean")!

    /// Phiên bản app: "1.1.10 (10)" — số ngắn kèm build để phân biệt các bản build cùng số.
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        if let build, build != short, !build.isEmpty { return "\(short) (\(build))" }
        return short
    }

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
                                  : "\(v.majorVersion).\(v.minorVersion)"
    }

    private func changeLanguage(to next: AppLanguage) {
        guard next != language else { return }
        language = next
        next.save()
        // Đang dọn dẹp thì không mời khởi động lại; nút trong hàng Ngôn ngữ vẫn chờ sẵn.
        askRelaunch = AppLanguage.needsRelaunch && !model.busy
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let current = (SMAppService.mainApp.status == .enabled)
        guard enabled != current else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            loginItemError = error.localizedDescription
        }
    }
}

func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
