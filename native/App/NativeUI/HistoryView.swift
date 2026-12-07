import SwiftUI
import DeepCleanCore

// Trang Lịch sử quét: mở lại kết quả đã lưu mà không cần quét lại.

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Page("Lịch sử quét") {
            Button("Xóa lịch sử…", systemImage: "trash") { confirm = true }
                .disabled(model.history.isEmpty || model.busy)
        } content: {
            List {
                ForEach(model.history.reversed()) { result in
                    HStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.date.formatted(date: .abbreviated, time: .shortened))
                            Text("\(result.items.count) mục · \(result.visited) thư mục đã duyệt")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Text(bytes(result.total)).monospacedDigit().foregroundStyle(.secondary)
                        Button("Mở lại") { model.show(result) }
                            .disabled(model.busy)
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.inset)
            .overlay {
                if model.history.isEmpty {
                    ContentUnavailableView("Chưa có lần quét nào", systemImage: "clock",
                                           description: Text("Quét máy Mac để lưu kết quả đầu tiên."))
                }
            }
            .confirmationDialog("Xóa toàn bộ lịch sử quét?", isPresented: $confirm) {
                Button("Xóa lịch sử", role: .destructive) { model.clearHistory() }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("\(model.history.count) lượt quét sẽ bị xóa khỏi máy này và không thể khôi phục. Dữ liệu trên ổ đĩa không bị ảnh hưởng.")
            }
        }
    }

    @State private var confirm = false
}
