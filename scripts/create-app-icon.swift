// Vẽ icon ứng dụng phong cách App Store (macOS Big Sur+) bằng AppKit + SF Symbols — không cần tài nguyên ngoài.
// Squircle bo góc liên tục, gradient cyan → xanh, viền sáng phía trên, đổ bóng dưới tile, glyph trắng có chiều sâu.
import AppKit

guard CommandLine.arguments.count == 2 else { fatalError("Usage: create-app-icon.swift <output.iconset>") }
let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// Squircle (siêu elip) — gần với "continuous corner" của icon Apple hơn roundedRect.
func squircle(in rect: NSRect, exponent n: CGFloat = 4) -> NSBezierPath {
    let path = NSBezierPath()
    let a = rect.width / 2, b = rect.height / 2
    let cx = rect.midX, cy = rect.midY
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * copysign(pow(abs(c), 2 / n), c)
        let y = cy + b * copysign(pow(abs(s), 2 / n), s)
        i == 0 ? path.move(to: NSPoint(x: x, y: y)) : path.line(to: NSPoint(x: x, y: y))
    }
    path.close()
    return path
}

for side in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = side * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { fatalError("bitmap") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        let p = CGFloat(pixels)
        let small = pixels <= 32

        // Lưới icon macOS: tile 824/1024, căn giữa, hơi lệch lên để chừa chỗ cho bóng.
        let inset = p * 100 / 1024
        let tile = NSRect(x: inset, y: inset + p * 0.008, width: p - inset * 2, height: p - inset * 2)
        let shape = squircle(in: tile)

        // 1. Đổ bóng dưới tile.
        NSGraphicsContext.saveGraphicsState()
        let drop = NSShadow()
        drop.shadowColor = NSColor.black.withAlphaComponent(0.32)
        drop.shadowOffset = NSSize(width: 0, height: -p * 0.012)
        drop.shadowBlurRadius = p * 0.028
        drop.set()
        rgb(20, 90, 220).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 2. Nền gradient cyan → xanh dương như App Store.
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGradient(colors: [rgb(26, 200, 252), rgb(22, 140, 245), rgb(18, 88, 226)],
                   atLocations: [0, 0.5, 1], colorSpace: .sRGB)?.draw(in: tile, angle: -90)

        // 3. Ánh sáng dịu phủ nửa trên (gradient tuyến tính, không mép cứng).
        if !small {
            NSGradient(colors: [NSColor.white.withAlphaComponent(0), NSColor.white.withAlphaComponent(0.18)],
                       atLocations: [0, 1], colorSpace: .sRGB)?
                .draw(in: NSRect(x: tile.minX, y: tile.midY - tile.height * 0.1,
                                 width: tile.width, height: tile.height * 0.6), angle: 90)
        }
        NSGraphicsContext.restoreGraphicsState()

        // 4. Viền trong mảnh: sáng ở mép trên, tối ở mép dưới — tạo cảm giác nổi khối.
        if !small {
            let rim = squircle(in: tile.insetBy(dx: p * 0.0025, dy: p * 0.0025))
            rim.lineWidth = p * 0.005
            for (half, color) in [(NSRect(x: 0, y: tile.maxY - tile.height * 0.22, width: p, height: p), NSColor.white.withAlphaComponent(0.3)),
                                  (NSRect(x: 0, y: 0, width: p, height: tile.minY + tile.height * 0.22), NSColor.black.withAlphaComponent(0.12))] {
                NSGraphicsContext.saveGraphicsState()
                shape.addClip()
                NSBezierPath(rect: half).addClip()
                color.setStroke()
                rim.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
        }

        // 5. Glyph trắng đậm, có bóng mềm để tách khỏi nền.
        let weight: NSFont.Weight = small ? .bold : .semibold
        let config = NSImage.SymbolConfiguration(pointSize: p * (small ? 0.46 : 0.40), weight: weight)
            .applying(.init(paletteColors: [.white, .white]))
        if let symbol = NSImage(systemSymbolName: "sparkle.magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let size = symbol.size
            let rect = NSRect(x: (p - size.width) / 2, y: (p - size.height) / 2 + p * 0.004,
                              width: size.width, height: size.height)
            NSGraphicsContext.saveGraphicsState()
            if !small {
                let glyphShadow = NSShadow()
                glyphShadow.shadowColor = rgb(0, 40, 120, 0.35)
                glyphShadow.shadowOffset = NSSize(width: 0, height: -p * 0.008)
                glyphShadow.shadowBlurRadius = p * 0.02
                glyphShadow.set()
            }
            symbol.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }

        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(side)x\(side)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: outputURL.appendingPathComponent(name))
    }
}
