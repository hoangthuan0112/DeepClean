// Vẽ icon ứng dụng macOS (Big Sur+) bằng AppKit.
// Hình chủ đạo là minh hoạ "Search" của Photonix (@photonix/illustrations) —
// đúng file ảnh mà app dùng làm logo qua PhxIllustrationView(.search), tức bản
// Figma render chính thức với progressive blur và hạt grain đã nung sẵn.
// Nền tile là token backgroundNeutralPrimaryInverse (#111111) nên dùng bản minh
// hoạ cho giao diện tối: phần nhạt dần của nét tan vào nền đúng như thiết kế.
// Ảnh lấy từ repo photonix cạnh repo này (giống Package.swift) để luôn khớp bản
// mới nhất; không có thì quay về bản chép trong scripts/assets.
// Icon trên thanh menu là chuyện khác: ở đó phải là template đơn sắc, xem
// native/Sources/DeepClean/PhotonixSearchArt.swift.
import AppKit

// --dev vẽ thêm lưới blueprint lên nền tile, để bản thử nghiệm cài song song
// bản phát hành vẫn phân biệt được ngay trên Dock (xem scripts/dev.sh).
let args = CommandLine.arguments.dropFirst().filter { $0 != "--dev" }
let isDevIcon = CommandLine.arguments.contains("--dev")
guard args.count == 1 else { fatalError("Usage: create-app-icon.swift <output.iconset> [--dev]") }
let outputURL = URL(fileURLWithPath: args[args.startIndex])
try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let illustrations = "../../photonix/native/ios/PhotonixUI/Sources/PhotonixUI/Resources/PhotonixIllustrations.xcassets/Accent/IllustrationAccentSearch.imageset/"
// Nền tối dùng bản minh hoạ cho giao diện tối; nền giấy blueprint của bản thử
// nghiệm là mặt sáng, nên lấy bản cho giao diện sáng (nét viền đậm, tan dần ra
// trắng) — đặt bản tối lên đó sẽ đục.
let artCandidates = (isDevIcon
    ? [scriptDir.appendingPathComponent(illustrations + "Search@3x.png"),
       scriptDir.appendingPathComponent("assets/photonix-illustration-search-accent-light@3x.png"),
       scriptDir.appendingPathComponent(illustrations + "SearchDark@3x.png"),
       scriptDir.appendingPathComponent("assets/photonix-illustration-search-accent-dark@3x.png")]
    : [scriptDir.appendingPathComponent(illustrations + "SearchDark@3x.png"),
       scriptDir.appendingPathComponent("assets/photonix-illustration-search-accent-dark@3x.png")]
).map { $0.standardizedFileURL }

guard let artURL = artCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
      let artwork = NSImage(contentsOf: artURL) else {
    fatalError("Không tìm thấy minh hoạ Search của Photonix:\n" + artCandidates.map(\.path).joined(separator: "\n"))
}

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    rgb(CGFloat((value >> 16) & 0xFF), CGFloat((value >> 8) & 0xFF), CGFloat(value & 0xFF), alpha)
}

/// `backgroundNeutralPrimaryInverse` của Photonix ở giao diện sáng (CoreTokens.colorGray950).
let backgroundPrimaryInverse = hex(0x111111)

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
        // Từ 64px trở xuống phần nhạt dần của minh hoạ gần như biến mất.
        let faint = pixels <= 64

        // Lưới icon macOS: tile 824/1024, căn giữa, hơi lệch lên để chừa chỗ cho bóng.
        let inset = p * 100 / 1024
        let tile = NSRect(x: inset, y: inset + p * 0.008, width: p - inset * 2, height: p - inset * 2)
        let shape = squircle(in: tile)

        // 1. Đổ bóng dưới tile.
        NSGraphicsContext.saveGraphicsState()
        let drop = NSShadow()
        drop.shadowColor = rgb(17, 17, 17, 0.26)
        drop.shadowOffset = NSSize(width: 0, height: -p * 0.012)
        drop.shadowBlurRadius = p * 0.028
        drop.set()
        if isDevIcon {
            // Bản thử nghiệm: nền giấy blueprint, sáng dần từ dưới phải lên trên
            // trái, thay cho nền tối — giống cách Mac PowerToys đánh dấu bản Dev.
            let paper = NSGradient(colors: [hex(0x4FA0F6), hex(0x1668CE)])
            paper?.draw(in: shape, angle: -65)
        } else {
            // Nền tile là token backgroundNeutralPrimaryInverse của Photonix
            // (#111111) — đúng mặt nền mà bản minh hoạ tối được vẽ để đặt lên.
            backgroundPrimaryInverse.setFill()
            shape.fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // 1b. Nét vẽ kỹ thuật trên giấy blueprint: lưới ô vuông, vòng tròn đồng
        //     tâm và hai đường chéo, đều là nét trắng rất mờ nằm DƯỚI hình minh hoạ.
        if isDevIcon && !small {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let line = max(0.75, p * 0.0022)

            let grid = NSBezierPath()
            let step = tile.width / 8
            var offset = tile.minX + step
            while offset < tile.maxX - 0.5 {
                grid.move(to: NSPoint(x: offset, y: tile.minY))
                grid.line(to: NSPoint(x: offset, y: tile.maxY))
                offset += step
            }
            offset = tile.minY + step
            while offset < tile.maxY - 0.5 {
                grid.move(to: NSPoint(x: tile.minX, y: offset))
                grid.line(to: NSPoint(x: tile.maxX, y: offset))
                offset += step
            }
            grid.lineWidth = line
            NSColor.white.withAlphaComponent(0.26).setStroke()
            grid.stroke()

            let guides = NSBezierPath()
            let center = NSPoint(x: tile.midX, y: tile.midY)
            for ratio in [0.22, 0.34, 0.46] {
                let r = tile.width * ratio
                guides.appendOval(in: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
            guides.move(to: NSPoint(x: tile.minX, y: tile.minY))
            guides.line(to: NSPoint(x: tile.maxX, y: tile.maxY))
            guides.move(to: NSPoint(x: tile.minX, y: tile.maxY))
            guides.line(to: NSPoint(x: tile.maxX, y: tile.minY))
            guides.lineWidth = line
            NSColor.white.withAlphaComponent(0.2).setStroke()
            guides.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 2. Viền trong mảnh ở mép trên: nét sáng rất nhạt để tile tối không bẹt
        //    và không chảy vào nền tối của Dock; mép dưới để nguyên.
        if !small {
            let rim = squircle(in: tile.insetBy(dx: p * 0.0025, dy: p * 0.0025))
            rim.lineWidth = p * 0.005
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSBezierPath(rect: NSRect(x: 0, y: tile.maxY - tile.height * 0.3, width: p, height: p)).addClip()
            NSColor.white.withAlphaComponent(0.14).setStroke()
            rim.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 3. Minh hoạ Search. Canvas Figma là 96×96 nhưng kính lúp chỉ chiếm
        //    x 12…86, y 12…86, nên ô ảnh được phóng to hơn tile rồi dịch lại cho
        //    khối kính nằm giữa theo lưới icon.
        let unit = tile.width * (faint ? 0.9 : 0.82) / 96
        let artBox = NSRect(x: tile.midX - 49 * unit, y: tile.midY - 47 * unit + p * 0.004,
                            width: 96 * unit, height: 96 * unit)
        NSGraphicsContext.saveGraphicsState()
        // Vẽ chồng một lượt nữa để đậm lên, vẫn đúng hình chứ không vẽ lại nét.
        for _ in 0..<(faint ? 2 : 1) {
            artwork.draw(in: artBox, from: .zero, operation: .sourceOver, fraction: 1,
                         respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(side)x\(side)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: outputURL.appendingPathComponent(name))
    }
}
