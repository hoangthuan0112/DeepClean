// swift-tools-version: 5.9
import PackageDescription

// Chỉ dùng SwiftUI/AppKit của hệ thống: không có dependency bên ngoài.
let package = Package(
    name: "DeepClean",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DeepCleanCore", targets: ["DeepCleanCore"]),
        .executable(name: "DeepClean", targets: ["DeepClean"])
    ],
    targets: [
        .target(name: "DeepCleanCore", resources: [.process("Resources")]),
        .executableTarget(name: "DeepClean", dependencies: ["DeepCleanCore"]),
        .testTarget(name: "DeepCleanCoreTests", dependencies: ["DeepCleanCore"])
    ]
)
