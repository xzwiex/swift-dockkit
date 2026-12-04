// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DockKit",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        // Link ONE of `DockKit` / `DockKitDynamic`, never both: both wrap the
        // same target, so linking both duplicates its classes and statics.
        // `DockKit` is automatic, so an app links it statically.
        // `DockKitDynamic` is for hosts that share one copy between an app and
        // its extension bundle (upstream's always-on use).
        .library(
            name: "DockKit",
            targets: ["DockKit"]
        ),
        .library(
            name: "DockKitDynamic",
            type: .dynamic,
            targets: ["DockKit"]
        )
    ],
    targets: [
        .target(
            name: "DockKit",
            dependencies: [],
            path: "DockKit/Sources/DockKit"
        ),
        .testTarget(
            name: "DockKitTests",
            dependencies: ["DockKit"],
            path: "DockKit/Tests/DockKitTests"
        )
    ]
)
