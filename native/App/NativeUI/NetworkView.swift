import SwiftUI
import DeepCleanCore

// Trang Mạng và ô Mạng trong popover thanh menu. Logic ở App/NetworkModel.swift.

struct NetworkView: View {
    @ObservedObject var network: NetworkModel
    @State private var range = NetworkRange.sixHours
    @State private var confirmClear = false
    @State private var exportError: String?

    var body: some View {
        Page("Mạng") {
            Button("Sao chép báo cáo", systemImage: "doc.on.doc") { copy(network.report) }
                .help("Sao chép kết luận, ba chặng và các đợt mất gói để gửi nhà mạng")
            Button("Xuất CSV…", systemImage: "square.and.arrow.up") { exportError = network.exportCSV() }
                .help("Lưu số liệu từng phút của 7 ngày gần nhất")
            Button("Xóa lịch sử mạng…", systemImage: "trash") { confirmClear = true }
                .disabled(network.incidents.isEmpty && network.minutes.isEmpty)
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top) {
                                VerdictLabel(verdict: network.verdict, font: .title3)
                                Spacer(minLength: 12)
                                SpeedText(rate: network.rate).font(.title3)
                            }
                            Text(network.verdict.advice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Divider()
                            StageRow(stages: network.stages, showsAddress: true)
                            if let connection = network.connectionText {
                                Text(connection).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .padding(6)
                    }
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Khoảng thời gian", selection: $range) {
                                ForEach(NetworkRange.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                            NetworkHistoryCharts(minutes: network.minutes, range: range, tint: .accentColor, secondary: .secondary)
                        }
                        .padding(6)
                    }
                    GroupBox("Các đợt mất gói trên 5%") {
                        VStack(alignment: .leading, spacing: 0) {
                            if network.incidents.isEmpty {
                                Text("Chưa ghi nhận đợt mất gói nào.").foregroundStyle(.secondary).padding(.vertical, 6)
                            }
                            ForEach(network.incidents.reversed()) { incident in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(incident.verdict.title)
                                        Text(incidentTime(incident)).font(.callout).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if network.ongoing?.id == incident.id { Text("Đang diễn ra").foregroundStyle(.orange) }
                                    Text(incidentLoss(incident)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 6)
                                if incident.id != network.incidents.first?.id { Divider() }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }
                .padding(16)
            }
            .onAppear { network.watch(); network.askNotifications() }
            .onDisappear { network.unwatch() }
            .confirmationDialog("Xóa lịch sử mạng?", isPresented: $confirmClear) {
                Button("Xóa lịch sử", role: .destructive) { network.clearHistory() }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Số liệu từng phút và các đợt mất gói sẽ bị xóa khỏi máy này và không thể khôi phục.")
            }
            .alert("Không lưu được tệp", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK") {}
            } message: { Text(exportError ?? "") }
        }
    }
}

private struct VerdictLabel: View {
    let verdict: NetworkVerdict
    var font: Font = .headline
    var body: some View {
        Label {
            Text(verdict.title).font(font).bold()
        } icon: {
            Image(systemName: verdict == .good ? "checkmark.circle.fill" : verdict == .measuring ? "ellipsis.circle"
                  : verdict == .offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                .foregroundStyle(verdict == .good ? .green : verdict == .measuring ? .secondary : .orange)
        }
    }
}

private struct SpeedText: View {
    let rate: NetworkRate
    var body: some View {
        Text(verbatim: "↓ \(rateText(rate.down))  ↑ \(rateText(rate.up))").monospacedDigit()
            .accessibilityLabel("Tải xuống \(rateText(rate.down)), tải lên \(rateText(rate.up))")
    }
}

/// Ba chặng theo đúng thứ tự gói tin đi: router → modem → Internet.
private struct StageRow: View {
    let stages: [NetworkModel.StageInfo]
    var showsAddress = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(stages) { stage in
                VStack(alignment: .leading, spacing: 2) {
                    Text(stage.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Text(stage.pingText).font(.headline).monospacedDigit()
                    Text("Mất \(stage.lossText)").font(.callout).monospacedDigit()
                        .foregroundStyle(stage.isBad ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    if showsAddress {
                        Text(stage.address ?? String(localized: "Không tìm thấy")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(stage.silent ? String(localized: "Chặng này không trả lời ping.") : "")
                if stage.id != stages.last?.id {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).padding(.top, 20)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

/// Ô Mạng trong popover thanh menu.
struct NetworkBox: View {
    @ObservedObject var network: NetworkModel
    let open: () -> Void
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VerdictLabel(verdict: network.verdict)
                    Spacer()
                    Button(action: open) { Image(systemName: "arrow.up.right") }
                        .buttonStyle(.borderless).help("Mở trang Mạng").accessibilityLabel("Mở trang Mạng")
                }
                StageRow(stages: network.stages)
                SpeedText(rate: network.rate).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } label: { Text("Mạng") }
        .onAppear { network.watch() }
        .onDisappear { network.unwatch() }
    }
}

/// Các dòng cài đặt về mạng.
struct NetworkSettingsSection: View {
    @ObservedObject var network: NetworkModel
    @State private var modem = ""
    var body: some View {
        Section {
            Toggle(isOn: $network.background) {
                Text("Theo dõi mạng ở chế độ nền")
                Text("Ping router, modem và 1.1.1.1 mỗi 2 giây để ghi lịch sử. Tắt thì chỉ đo khi bạn mở trang Mạng, popover hoặc bật số liệu trên thanh menu.")
            }
            Toggle(isOn: $network.notifies) {
                Text("Thông báo khi mất gói quá 5%")
                Text(network.notificationsDenied && network.notifies
                     ? "macOS đang chặn thông báo của Deep Clean. Bật lại trong Cài đặt hệ thống › Thông báo."
                     : "Nhiều nhất một thông báo mỗi 10 phút.")
            }
            LabeledContent {
                TextField("Địa chỉ modem", text: $modem, prompt: Text("Tự dò"))
                    .labelsHidden().frame(width: 150).multilineTextAlignment(.trailing)
                    .onSubmit { if !network.setModemAddress(modem) { modem = network.modemAddress } }
            } label: {
                Text("Địa chỉ modem")
                Text("Chỉ cần nhập khi modem có địa chỉ riêng mà app không tự tìm ra. Nhấn Return để lưu.")
            }
        } header: { Text("Mạng") }
        .onAppear { modem = network.modemAddress }
    }
}

struct NetworkMenuBarToggles: View {
    @ObservedObject var network: NetworkModel
    var body: some View {
        Toggle(isOn: $network.showsSpeed) {
            Text("Hiện tốc độ mạng trên thanh menu")
            Text("Tải xuống và tải lên, dạng chữ cạnh biểu tượng.")
        }
        Toggle("Hiện ping trên thanh menu", isOn: $network.showsPing)
        Toggle("Hiện % mất gói trên thanh menu", isOn: $network.showsLoss)
    }
}
