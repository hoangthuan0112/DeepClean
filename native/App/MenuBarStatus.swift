import AppKit
import DeepCleanCore

// Chữ cạnh biểu tượng trên thanh menu: "↓ 12 MB/s  ↑ 1 MB/s  18 ms  0%".
// Chữ nằm bên trái, biểu tượng ở mép phải: macOS neo mép phải và nới mục sang trái,
// nên biểu tượng đứng yên khi số dài ra.
// Vẽ biểu tượng và chữ thành một ảnh template, vì nhãn MenuBarExtra chỉ nhận một ảnh,
// và để giữ chỗ cho số hai chữ số: thanh menu ít xô lệch khi số đổi mà vẫn gọn.

@MainActor
enum MenuBarStatus {
    /// Mỗi mục: chữ đang hiện và bề rộng tối thiểu giữ cho nó; số dài hơn thì ô tự nới.
    private static func items(_ network: NetworkModel) -> [(text: String, reserved: String)] {
        var items: [(String, String)] = []
        if network.showsSpeed {
            items.append(("↓ " + rateText(network.rate.down), "↓ 88 KB/s"))
            items.append(("↑ " + rateText(network.rate.up), "↑ 88 KB/s"))
        }
        let measured = network.verdict != .offline && !network.internet.samples.isEmpty
        if network.showsPing { items.append((measured ? network.internet.last.map(milliseconds) ?? "– ms" : "– ms", "88 ms")) }
        if network.showsLoss { items.append((measured ? lossText(network.internet.loss) : "–%", "0%")) }
        return items
    }

    static func image(icon: NSImage, network: NetworkModel) -> NSImage {
        let items = items(network)
        guard !items.isEmpty else { return icon }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.black
        ]
        let gap: CGFloat = 6, height: CGFloat = 18
        let cells = items.map { item -> (NSAttributedString, CGFloat) in
            let text = NSAttributedString(string: item.text, attributes: attributes)
            return (text, ceil(max(text.size().width, (item.reserved as NSString).size(withAttributes: attributes).width)))
        }
        let width = icon.size.width + cells.reduce(0) { $0 + gap + $1.1 }
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            icon.draw(in: NSRect(x: width - icon.size.width, y: (height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
            var x: CGFloat = 0
            for (text, slot) in cells {
                let size = text.size()
                // Canh phải trong ô, để chữ luôn sát biểu tượng.
                text.draw(at: NSPoint(x: x + slot - size.width, y: (height - size.height) / 2))
                x += slot + gap
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = (["Deep Clean"] + items.map(\.text)).joined(separator: ", ")
        return image
    }

    static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: "Deep Clean")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) ?? NSImage()
    }
}
