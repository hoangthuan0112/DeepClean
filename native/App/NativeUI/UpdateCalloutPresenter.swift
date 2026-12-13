import AppKit
import Combine
import SwiftUI

/// Bản native vẽ bong bóng của UpdateCallout bằng SwiftUI chuẩn, trong một panel
/// riêng trỏ vào biểu tượng trên thanh menu. Bản native không liên kết Sparkle nên
/// thực tế không bao giờ hiện; file này giữ cho bản native build được và vẫn có
/// bong bóng nếu sau này phát hành.
///
/// Dùng panel riêng thay vì NSPopover: kính của popover để lộ thứ phía sau, nên
/// popover sáng đè lên cửa sổ tối thành màu xám và chữ nhạt đi; còn popover gắn
/// vào nút trên thanh menu thì khiến MenuBarExtra mở menu của nó ra.
@MainActor
enum UpdateCalloutPresenter {
    private static var panel: NSPanel?
    private static var menuObserver: AnyCancellable?

    static func present(version: String, onRestart: @escaping @MainActor () -> Void) {
        show(version: version, onRestart: onRestart, attempt: 0)
    }

    private static func show(version: String, onRestart: @escaping @MainActor () -> Void, attempt: Int) {
        guard panel == nil else { return }
        // Lúc mới mở app, biểu tượng có thể chưa lên thanh menu; thử lại một lúc.
        guard let button = statusItemButton(), let window = button.window, let screen = window.screen else {
            if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    show(version: version, onRestart: onRestart, attempt: attempt + 1)
                }
            }
            return
        }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))

        func content(arrowX: CGFloat) -> UpdateCalloutView {
            UpdateCalloutView(
                version: version,
                arrowX: arrowX,
                onRestart: { close(); onRestart() },
                onLater: { close() }
            )
        }
        let host = NSHostingView(rootView: content(arrowX: 0))
        let size = host.fittingSize
        // Căn giữa dưới biểu tượng, không tràn khỏi màn hình; mũi tên theo biểu tượng.
        let margin: CGFloat = 8
        let visible = screen.visibleFrame
        let x = min(max(icon.midX - size.width / 2, visible.minX + margin), visible.maxX - margin - size.width)
        let frame = NSRect(x: x, y: icon.minY - size.height - 2, width: size.width, height: size.height)
        host.rootView = content(arrowX: icon.midX - x)
        host.frame = NSRect(origin: .zero, size: size)

        let panel = CalloutPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        // Sáng/tối theo NSApp.appearance, tức lựa chọn Giao diện trong Cài đặt, như menu.
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        self.panel = panel

        // Mở menu cũng là trả lời: cửa sổ của menu thành key khi nó mở ra.
        menuObserver = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .receive(on: RunLoop.main)
            .sink { note in
                guard let window = note.object as? NSWindow,
                      window.className.contains("MenuBarExtraWindow") else { return }
                close()
            }
    }

    private static func close() {
        menuObserver = nil
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; panel.animator().alphaValue = 0 },
                                             completionHandler: { panel.orderOut(nil) })
    }

    /// Nút biểu tượng của app trên thanh menu. MenuBarExtra của SwiftUI không đưa
    /// ra NSStatusItem, nên tìm nút trong cửa sổ thanh trạng thái AppKit tạo cho nó.
    private static func statusItemButton() -> NSView? {
        for window in NSApp.windows where window.className.contains("NSStatusBarWindow") && window.isVisible {
            if let button = find(NSStatusBarButton.self, in: window.contentView) { return button }
        }
        return nil
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let match = find(type, in: subview) { return match }
        }
        return nil
    }
}

/// Nhận cú bấm vào nút mà không kéo app lên trước.
private final class CalloutPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Nội dung bong bóng: biểu tượng, tiêu đề, phiên bản đã tải và hai nút.
private struct UpdateCalloutView: View {
    let version: String
    /// Vị trí đỉnh mũi tên, tính từ mép trái.
    let arrowX: CGFloat
    let onRestart: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(UpdateCallout.title).font(.headline)
                    Text(UpdateCallout.message(version))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "arrow.down.circle")
            }
            HStack {
                Spacer()
                Button(UpdateCallout.laterLabel, action: onLater)
                Button(UpdateCallout.restartLabel, action: onRestart)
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

/// Hình chữ nhật bo góc có mũi tên ở cạnh trên, đỉnh mũi tên ở `arrowX`: viền của
/// bong bóng. Nội dung nằm thấp hơn mép trên `CalloutBubble.arrowHeight`.
private struct CalloutBubble: Shape {
    static let arrowHeight: CGFloat = 11
    static let arrowWidth: CGFloat = 32
    var arrowX: CGFloat
    var cornerRadius: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: rect.minX, y: rect.minY + Self.arrowHeight,
                          width: rect.width, height: rect.height - Self.arrowHeight)
        let half = Self.arrowWidth / 2
        let tip = min(max(arrowX, body.minX + cornerRadius + half), body.maxX - cornerRadius - half)
        let r = min(cornerRadius, body.width / 2, body.height / 2)
        // Một đường viền liền, để nét vẽ chạy quanh mũi tên chứ không cắt ngang chân nó.
        var path = Path()
        path.move(to: CGPoint(x: body.minX + r, y: body.minY))
        // Mũi tên như macOS vẽ cho popover: chân loe vào cạnh, hai sườn thẳng, đỉnh bo tròn.
        let base = body.minY, top = rect.minY
        let flare: CGFloat = 7, tipRound: CGFloat = 2.6
        path.addLine(to: CGPoint(x: tip - half, y: base))
        path.addQuadCurve(to: CGPoint(x: tip - half + flare, y: base - 3.2),
                          control: CGPoint(x: tip - half + flare * 0.55, y: base))
        path.addLine(to: CGPoint(x: tip - tipRound, y: top + 1.3))
        path.addQuadCurve(to: CGPoint(x: tip + tipRound, y: top + 1.3),
                          control: CGPoint(x: tip, y: top - 0.4))
        path.addLine(to: CGPoint(x: tip + half - flare, y: base - 3.2))
        path.addQuadCurve(to: CGPoint(x: tip + half, y: base),
                          control: CGPoint(x: tip + half - flare * 0.55, y: base))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY),
                    tangent2End: CGPoint(x: body.maxX, y: body.maxY), radius: r)
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY),
                    tangent2End: CGPoint(x: body.minX, y: body.maxY), radius: r)
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY),
                    tangent2End: CGPoint(x: body.minX, y: body.minY), radius: r)
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY),
                    tangent2End: CGPoint(x: body.maxX, y: body.minY), radius: r)
        path.closeSubpath()
        return path
    }
}
