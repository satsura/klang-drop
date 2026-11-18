// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "KlangDrop",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "KlangDrop", path: "Sources/KlangDrop"),
        .testTarget(name: "KlangDropTests", dependencies: ["KlangDrop"], path: "Tests/KlangDropTests"),
    ]
)
