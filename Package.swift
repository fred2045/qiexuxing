// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QieXuXing",
    platforms: [.macOS(.v14)],
    products: [
        // 纯逻辑状态机核心（Foundation only，可独立单测）
        .library(name: "QieXuXingCore", targets: ["QieXuXingCore"]),
        // macOS 菜单栏 App
        .executable(name: "QieXuXing", targets: ["QieXuXing"]),
    ],
    targets: [
        // MARK: - Domain（纯 Foundation，无 AppKit / SwiftUI 依赖）
        .target(name: "QieXuXingCore"),

        // MARK: - App（Services + UI + App 入口）
        .executableTarget(
            name: "QieXuXing",
            dependencies: ["QieXuXingCore"],
            resources: [.process("Resources")]
        ),

        // MARK: - Tests
        .testTarget(
            name: "QieXuXingCoreTests",
            dependencies: ["QieXuXingCore"]
        ),
    ]
)
