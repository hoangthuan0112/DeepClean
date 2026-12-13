// swift-tools-version: 5.9
import PackageDescription

// Lõi của Deep Clean: quét, luật dọn dẹp, số liệu hệ thống. Không phụ thuộc giao diện
// hay framework trả phí nào, nên ai cũng clone về chạy `swift test` được.
let package = Package(
    name: "DeepCleanCore",
    // Chuỗi gốc viết bằng tiếng Việt; bản dịch nằm trong Resources/*.xcstrings.
    defaultLocalization: "vi",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DeepCleanCore", targets: ["DeepCleanCore"])
    ],
    targets: [
        .target(name: "DeepCleanCore", resources: [.process("Resources")]),
        .testTarget(name: "DeepCleanCoreTests", dependencies: ["DeepCleanCore"])
    ]
)
