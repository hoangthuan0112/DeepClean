// swift-tools-version: 5.9
import PackageDescription

// Giao diện dùng PhotonixUI, mua bản quyền và tải từ registry Photonix
// (https://npm.photonix.dev/swift, cấu hình trong .swiftpm/configuration/registries.json).
// Mỗi máy/CI cần đăng nhập registry bằng install token trước khi build.
// Chỉ nâng phiên bản khi có yêu cầu: đổi số trong `exact:` bên dưới.
let package = Package(
    name: "DeepClean",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DeepCleanCore", targets: ["DeepCleanCore"]),
        .library(name: "DeepCleanDesign", targets: ["DeepCleanDesign"]),
        .executable(name: "DeepClean", targets: ["DeepClean"])
    ],
    dependencies: [
        .package(id: "photonix.PhotonixUI", exact: "4.7.0")
    ],
    targets: [
        .target(name: "DeepCleanCore", resources: [.process("Resources")]),
        .target(name: "DeepCleanDesign", dependencies: [.product(name: "PhotonixUI", package: "photonix.PhotonixUI")]),
        .executableTarget(name: "DeepClean", dependencies: ["DeepCleanCore", "DeepCleanDesign"]),
        .testTarget(name: "DeepCleanCoreTests", dependencies: ["DeepCleanCore"])
    ]
)
