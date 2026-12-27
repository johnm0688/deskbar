// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Deskbar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DeskbarCore"),
        .executableTarget(name: "deskbar-hook", dependencies: ["DeskbarCore"]),
        .executableTarget(name: "Deskbar", dependencies: ["DeskbarCore"]),
        .testTarget(name: "DeskbarCoreTests", dependencies: ["DeskbarCore"]),
    ]
)
