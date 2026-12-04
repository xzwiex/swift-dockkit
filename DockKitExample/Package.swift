// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DockKitExample",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(path: "..")
    ],
    targets: [
        .executableTarget(
            name: "DockKitExample",
            dependencies: [.product(name: "DockKit", package: "swift-dockkit")],
            path: "DockKitExample"
        )
    ]
)
