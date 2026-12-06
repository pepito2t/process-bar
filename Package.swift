// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "process-bar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ProcessBar"),
        .testTarget(name: "ProcessBarTests", dependencies: ["ProcessBar"]),
    ]
)
