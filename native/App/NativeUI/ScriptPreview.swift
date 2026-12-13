import SwiftUI
import DeepCleanCore

// Xem trước script dọn dẹp rồi chạy: không xóa gì trước khi người dùng bấm chạy.

struct ScriptPreview: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let plan: CleanupPlan
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Script dọn dẹp").font(.title3).bold()
            Text("\(plan.steps) bước · thu hồi khoảng \(bytes(plan.total))")
                .foregroundStyle(.secondary).monospacedDigit()

            ScrollView {
                Text(plan.content)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 240)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            if model.running || model.finished {
                GroupBox("Kết quả") {
                    ScrollView {
                        Text(model.output.isEmpty ? String(localized: "Đang chạy…") : model.output)
                            .font(.callout.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 120)
                }
                if let code = model.exitCode {
                    Label(code == 0 ? "Hoàn tất" : "Kết thúc với mã \(code)",
                          systemImage: code == 0 ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(code == 0 ? .green : .orange)
                }
            }

            HStack {
                if let url = model.scriptURL {
                    Button("Hiện script trong Finder", systemImage: "folder") { model.reveal(url.path) }
                    Button("Sao chép script", systemImage: "doc.on.doc") { copy(plan.content) }
                }
                Spacer()
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Dọn dẹp") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
            }
        }
        .padding(20)
        .frame(width: 720)
        .confirmationDialog("Chạy \(plan.steps) bước dọn dẹp?", isPresented: $confirming) {
            Button("Dọn dẹp", role: .destructive) { model.execute() }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Dữ liệu đã xóa không thể hoàn tác. Đóng công cụ và dự án liên quan trước khi chạy.")
        }
    }
}
