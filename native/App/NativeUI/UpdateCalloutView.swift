import SwiftUI

/// Nội dung bong bóng trỏ vào biểu tượng thanh menu khi đã tải xong bản cập nhật
/// (UpdateCallout). Bản native không liên kết Sparkle nên không bao giờ hiện; file
/// này giữ cho cả hai bản cùng build được.
struct UpdateCalloutView: View {
    let version: String
    /// Vị trí đỉnh mũi tên, tính từ mép trái.
    let arrowX: CGFloat
    let onRestart: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Có bản cập nhật mới").font(.headline)
                    Text("Deep Clean \(version) đã tải xong. Cài xong, app sẽ tự mở lại.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "arrow.down.circle")
            }
            HStack {
                Spacer()
                Button("Để sau", action: onLater)
                Button("Cập nhật ngay", action: onRestart)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 320)
        .padding(.top, CalloutBubble.arrowHeight)
        .background(CalloutBubble(arrowX: arrowX).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(CalloutBubble(arrowX: arrowX).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}
