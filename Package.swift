// swift-tools-version: 6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Editai",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Editai", targets: ["Editai"]),
        .executable(name: "editai-render", targets: ["EditaiRender"]),
        .library(name: "EditaiCore", targets: ["EditaiCore"]),
    ],
    targets: [
        .target(name: "EditaiCore", swiftSettings: v5),
        .executableTarget(name: "Editai", dependencies: ["EditaiCore"], swiftSettings: v5),
        .executableTarget(name: "EditaiRender", dependencies: ["EditaiCore"], path: "Sources/editai-render", swiftSettings: v5),
    ]
)
