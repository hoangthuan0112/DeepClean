import SwiftUI
import DeepCleanCore

// Trang Smart Scan: trước khi quét, trong khi quét, và tóm tắt kết quả.

struct SmartScanView: View {
    @EnvironmentObject private var model: AppModel
    let openResults: (Scope?) -> Void

    var body: some View {
        Page("Smart Scan") {
            Button {
                model.chooseFolder()
            } label: {
                Label("Chọn thư mục", systemImage: "folder.badge.plus")
            }
            .help("Quét một thư mục dự án (⌘O)")
            .disabled(model.busy)
        } content: {
            Group {
                if model.scanning {
                    ScanProgressView()
                } else if let result = model.latest {
                    ScanSummaryView(result: result, openResults: openResults)
                } else {
                    ScanStartView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Trước khi quét

private struct ScanStartView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(AppModel.deepScanKey) private var deepScan = false
    @AppStorage(AppModel.scanPromptFoldersKey) private var scanPromptFolders = false
    @StateObject private var monitor = SystemMonitor()

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 52))
                    .foregroundStyle(.tint)
                    .padding(.top, 28)
                VStack(spacing: 6) {
                    Text("Tìm cache và thư mục build còn sót lại")
                        .font(.title2).bold()
                    Text("Deep Clean chỉ đọc máy bạn rồi tạo script để bạn xem trước. Không xóa gì cho tới khi bạn đồng ý.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                Button {
                    model.scan()
                } label: {
                    Label("Quét máy Mac", systemImage: "sparkle.magnifyingglass").frame(minWidth: 150)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("r")
                .disabled(model.busy)

                Toggle("Quét chuyên sâu (thêm $TMPDIR và bộ cài macOS)", isOn: $deepScan)
                    .toggleStyle(.checkbox)

                Toggle("Quét cả Desktop, Documents và Downloads", isOn: $scanPromptFolders)
                    .toggleStyle(.checkbox)

                SystemSummaryBox(snapshot: monitor.snapshot, health: monitor.health) { model.requestedSidebar = .memory }
                    .frame(maxWidth: 560)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }
}

/// Dung lượng ổ, bộ nhớ và swap — cùng số liệu với thanh menu.
struct SystemSummaryBox: View {
    let snapshot: SystemSnapshot
    var health: DiskHealth?
    /// Chỉ thanh menu truyền vào; màn quét không hiện CPU và quạt.
    var sensors: SensorSnapshot?
    /// Mở trang Bộ nhớ từ dòng Swap (thu hồi swap cần chọn app để thoát).
    var openMemory: (() -> Void)? = nil

    var body: some View {
        GroupBox("Tình trạng máy") {
            VStack(spacing: 10) {
                if let disk = snapshot.disk {
                    MeterRow(title: disk.name,
                             detail: String(localized: "\(bytes(disk.available)) trống trên \(bytes(disk.total))")
                                + (health.map { " · \($0.title)" } ?? ""),
                             value: disk.usedFraction, systemImage: "internaldrive")
                }
                MeterRow(title: String(localized: "Bộ nhớ"),
                         detail: "\(bytes(snapshot.memoryUsed)) / \(bytes(snapshot.memoryTotal))",
                         value: snapshot.memoryFraction, systemImage: "memorychip") {
                    QuickFreeMemoryButton(memoryModel: AppSession.memory)
                }
                MeterRow(title: "Swap",
                         detail: snapshot.swapUsed > 0 ? bytes(snapshot.swapUsed) : String(localized: "Không dùng"),
                         value: snapshot.swapFraction, systemImage: "arrow.left.arrow.right") {
                    if let openMemory {
                        Button(action: openMemory) { Image(systemName: "arrow.up.right.circle") }
                            .buttonStyle(.borderless)
                            .help("Thu hồi swap: chọn ứng dụng để thoát hoặc khởi động lại")
                    }
                }
                if let sensors {
                    let temp = sensors.cpuTemperature.map { " · \(Int($0.rounded()))°C" } ?? ""
                    MeterRow(title: "CPU",
                             detail: (sensors.cpuUsage.map { "\(Int(($0 * 100).rounded()))%" } ?? "–") + temp,
                             value: sensors.cpuUsage ?? 0, systemImage: "cpu")
                    ForEach(Array(sensors.fans.enumerated()), id: \.offset) { i, fan in
                        MeterRow(title: sensors.fans.count > 1 ? String(localized: "Quạt \(i + 1)") : String(localized: "Quạt"),
                                 detail: String(localized: "\(Int(fan.rpm.rounded())) vòng/phút"),
                                 value: fan.fraction, systemImage: "fan")
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

struct MeterRow<Accessory: View>: View {
    let title: String
    let detail: String
    let value: Double
    let systemImage: String
    /// Nút thao tác nhanh bên phải dòng (vd. giải phóng RAM).
    @ViewBuilder var accessory: Accessory

    init(title: String, detail: String, value: Double, systemImage: String,
         @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title; self.detail = detail; self.value = value; self.systemImage = systemImage
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                ProgressView(value: value)
            }
            accessory
        }
    }
}

/// Nút chổi cạnh dòng Bộ nhớ: chạy purge ngay, rồi hiện kết quả ngắn trong tooltip và cạnh nút.
struct QuickFreeMemoryButton: View {
    @ObservedObject var memoryModel: MemoryModel
    var body: some View {
        HStack(spacing: 6) {
            if let result = memoryModel.quickResult {
                Text(result).font(.caption).foregroundStyle(memoryModel.quickResultFailed ? .orange : .green).lineLimit(1)
            }
            if memoryModel.activity == .purging {
                ProgressView().controlSize(.small).frame(width: 18)
            } else {
                Button { memoryModel.freeMemory() } label: { Image(systemName: "wand.and.sparkles") }
                    .buttonStyle(.borderless)
                    .disabled(memoryModel.working)
                    .help(memoryModel.quickResult ?? String(localized: "Giải phóng RAM: xả bộ nhớ đệm đĩa (cần mật khẩu quản trị)"))
            }
        }
    }
}

// MARK: - Đang quét

private struct ScanProgressView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            if let fraction = model.progress.fraction {
                ProgressView(value: fraction) {
                    Text("Đang quét…").font(.headline)
                } currentValueLabel: {
                    Text("\(Int((fraction * 100).rounded()))%").monospacedDigit()
                }
                .frame(maxWidth: 420)
            } else {
                ProgressView("Đang quét…").frame(maxWidth: 420)
            }
            Text(model.progress.message)
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle)
                .frame(maxWidth: 520)
            GroupBox {
                VStack(spacing: 8) {
                    InfoRow(label: "Dung lượng đã đo", value: bytes(model.progress.measuredBytes))
                    InfoRow(label: "Mục đã nhận diện", value: "\(model.progress.found)")
                    InfoRow(label: "Thư mục đã duyệt", value: "\(model.progress.visited)")
                }
                .padding(.vertical, 4)
            }
            .frame(maxWidth: 420)
            Button("Dừng quét", systemImage: "stop.fill") { model.cancelScan() }
                .keyboardShortcut(".", modifiers: .command)
            Spacer()
        }
        .padding(24)
    }
}

// MARK: - Tóm tắt kết quả

private struct ScanSummaryView: View {
    @EnvironmentObject private var model: AppModel
    let result: ScanResult
    let openResults: (Scope?) -> Void

    private var safeBytes: Int64 { uniqueBytes(result.items.filter { $0.category == .safe }) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox {
                    HStack(alignment: .center, spacing: 20) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Có thể thu hồi").font(.callout).foregroundStyle(.secondary)
                            Text(bytes(safeBytes)).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                            Text("\(result.items.count) mục · quét lúc \(result.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(spacing: 8) {
                            Button {
                                model.markRegenerable()
                                openResults(nil)
                            } label: {
                                Label("Đánh dấu mục an toàn", systemImage: "checkmark.circle").frame(minWidth: 180)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busy || model.regenerableIDs.isEmpty)
                            Button("Quét lại", systemImage: "arrow.clockwise") { model.scan() }
                                .disabled(model.busy)
                        }
                    }
                    .padding(.vertical, 6)
                }

                GroupBox("Theo phạm vi") {
                    VStack(spacing: 0) {
                        ForEach(Scope.allScopes, id: \.self) { scope in
                            let items = result.items.filter { $0.scope == scope }
                            Button { openResults(scope) } label: {
                                HStack {
                                    Label(scope.title, systemImage: scope.systemImage)
                                    Spacer()
                                    Text(bytes(uniqueBytes(items))).monospacedDigit().foregroundStyle(.secondary)
                                    Text("\(items.count)").monospacedDigit().foregroundStyle(.tertiary)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                            .disabled(items.isEmpty)
                            if scope != Scope.allScopes.last { Divider() }
                        }
                        Divider()
                        Button { openResults(nil) } label: {
                            HStack {
                                Label("Tất cả mục", systemImage: "list.bullet")
                                Spacer()
                                Text("\(result.items.count)").monospacedDigit().foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !result.skipped.isEmpty {
                    GroupBox("Bỏ qua") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(result.skipped) { skipped in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(displayPath(skipped.path)).lineLimit(1).truncationMode(.middle)
                                        Text(skipped.reason).font(.callout).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                    }
                }
            }
            .frame(maxWidth: 760)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

extension Scope {
    static var allScopes: [Scope] { [.global, .installed, .project] }
    var systemImage: String {
        switch self {
        case .global: return "internaldrive"
        case .installed: return "shippingbox"
        case .project: return "folder"
        }
    }
}
