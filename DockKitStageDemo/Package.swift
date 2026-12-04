// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DockKitStageDemo",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(path: "..")
    ],
    targets: [
        .executableTarget(
            name: "DockKitStageDemo",
            dependencies: [.product(name: "DockKit", package: "swift-dockkit")],
            path: "DockKitStageDemo"
        )
    ]
)
