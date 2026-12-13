import SwiftUI
import AppKit
import DeepCleanCore

// Trang Bộ nhớ: giải phóng RAM (purge) và thu hồi swap bằng cách thoát/khởi động lại app nặng.

struct MemoryView: View {
    @ObservedObject var memoryModel: MemoryModel
    @State private var sort = [KeyPathComparator(\MemoryConsumerRow.footprint, order: .reverse)]

    private var rows: [MemoryConsumerRow] {
        memoryModel.consumers.map(MemoryConsumerRow.init).sorted(using: sort)
    }

    var body: some View {
        Page("Bộ nhớ") {
            Button("Làm mới", systemImage: "arrow.clockwise") { memoryModel.refresh() }
                .disabled(memoryModel.working)
            Button {
                memoryModel.freeMemory()
            } label: {
                Label("Giải phóng RAM", systemImage: "memorychip")
            }
            .help("Xả bộ nhớ đệm đĩa bằng lệnh purge của macOS. Cần mật khẩu quản trị.")
            .disabled(memoryModel.working)
        } content: {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    MemoryOverview(snapshot: memoryModel.snapshot)
                    if let notice = memoryModel.notice {
                        NoticeBox(notice: notice) { memoryModel.notice = nil }
                    }
                    // Không dùng .fixedSize ở đây: Table bên dưới khi đó chiếm cả cửa sổ và che mất sidebar.
                    Text("Swap là phần RAM macOS tạm ghi ra ổ đĩa. Nó chỉ được trả lại khi ứng dụng giữ nó thoát, nên cách thu hồi swap là thoát hoặc khởi động lại những ứng dụng chiếm nhiều bộ nhớ dưới đây.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(16)

                Table(rows, sortOrder: $sort) {
                    TableColumn("") { row in
                        Toggle("", isOn: Binding(get: { memoryModel.selected.contains(row.id) },
                                                 set: { on in
                                                     if on { memoryModel.selected.insert(row.id) }
                                                     else { memoryModel.selected.remove(row.id) }
                                                 }))
                            .toggleStyle(.checkbox).labelsHidden()
                            .disabled(memoryModel.working)
                    }
                    .width(28)
                    TableColumn("Ứng dụng", value: \.name) { row in
                        HStack(spacing: 8) {
                            Image(nsImage: memoryModel.icon(for: row.consumer))
                                .resizable().frame(width: 18, height: 18)
                            Text(row.name)
                        }
                    }
                    TableColumn("Tiến trình", value: \.processCount) { row in
                        Text("\(row.processCount)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .width(min: 70, ideal: 80)
                    TableColumn("Bộ nhớ", value: \.footprint) { row in
                        Text(row.footprint > 0 ? memory(row.footprint) : "—").monospacedDigit()
                    }
                    .width(min: 90, ideal: 110)
                }
                .overlay {
                    if memoryModel.consumers.isEmpty {
                        if memoryModel.loading {
                            ProgressView("Đang đọc ứng dụng đang mở…")
                        } else {
                            ContentUnavailableView("Không có ứng dụng nào đang mở", systemImage: "memorychip")
                        }
                    }
                }

                Divider()
                HStack(spacing: 12) {
                    Toggle("Mở lại sau khi thoát", isOn: $memoryModel.reopen)
                        .toggleStyle(.checkbox)
                        .help("Thoát rồi mở lại: trình duyệt và phần lớn ứng dụng khôi phục cửa sổ cũ, còn swap được trả lại.")
                    Spacer()
                    if memoryModel.activity != nil {
                        ProgressView().controlSize(.small)
                        Text(memoryModel.activity == .purging ? "Đang xả bộ nhớ đệm…" : "Đang thoát ứng dụng…")
                            .foregroundStyle(.secondary)
                    } else if !memoryModel.selected.isEmpty {
                        Text("\(memoryModel.selected.count) đã chọn · \(memory(memoryModel.chosenFootprint))")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Button {
                        memoryModel.quitSelected()
                    } label: {
                        Label(memoryModel.reopen ? "Khởi động lại" : "Thoát ứng dụng",
                              systemImage: memoryModel.reopen ? "arrow.clockwise.circle" : "xmark.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(memoryModel.chosen.isEmpty || memoryModel.working)
                    .help("Thoát êm các ứng dụng đã chọn. Ứng dụng có tài liệu chưa lưu sẽ hỏi trước khi thoát.")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .onAppear { memoryModel.start() }
            .onDisappear { memoryModel.stop() }
        }
    }
}

/// RAM, phần nén, swap và áp lực bộ nhớ.
private struct MemoryOverview: View {
    let snapshot: SystemSnapshot

    var body: some View {
        let s = snapshot
        let pressure: (LocalizedStringKey, Color) = s.pressure >= 4 ? ("Cao", Color.red) : s.pressure >= 2 ? ("Vừa", Color.orange) : ("Thấp", Color.green)
        GroupBox {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("RAM đang dùng") {
                        Text("\(memory(s.memoryUsed)) / \(memory(s.memoryTotal))").monospacedDigit()
                    }
                    ProgressView(value: s.memoryFraction)
                        .tint(s.pressure >= 4 ? .red : s.pressure >= 2 ? .orange : nil)
                    LabeledContent("Đã nén") { Text(memory(s.compressed)).monospacedDigit() }
                    LabeledContent("Áp lực bộ nhớ") {
                        Label(pressure.0, systemImage: "circle.fill").foregroundStyle(pressure.1)
                            .labelStyle(.titleAndIcon).imageScale(.small)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Swap đang dùng") { Text(memory(s.swapUsed)).monospacedDigit() }
                    ProgressView(value: s.swapFraction)
                        .tint(s.swapFraction >= 0.5 ? .red : s.swapFraction >= 0.25 ? .orange : nil)
                    LabeledContent("Đã cấp") { Text(memory(s.swapTotal)).monospacedDigit() }
                    LabeledContent("So với RAM") { Text("\(Int((s.swapFraction * 100).rounded()))%").monospacedDigit() }
                }
            }
            // Divider dọc tự giãn hết chiều cao: giữ khung cao đúng bằng nội dung.
            .fixedSize(horizontal: false, vertical: true)
            .padding(6)
        }
    }
}

private struct NoticeBox: View {
    let notice: MemoryModel.Notice
    let close: () -> Void
    var body: some View {
        GroupBox {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? .orange : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).bold()
                    Text(notice.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Ẩn thông báo")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Một dòng trong bảng ứng dụng đang mở.
struct MemoryConsumerRow: Identifiable {
    let consumer: MemoryConsumer
    var id: String { consumer.id }
    var name: String { consumer.name }
    var footprint: Int64 { consumer.footprint }
    var processCount: Int { consumer.processCount }
}
