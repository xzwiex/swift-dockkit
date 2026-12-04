// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DockKitCustomRendererExample",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(path: "..")
    ],
    targets: [
        .executableTarget(
            name: "DockKitCustomRendererExample",
            dependencies: [.product(name: "DockKit", package: "swift-dockkit")],
            path: "Sources"
        )
    ]
)
