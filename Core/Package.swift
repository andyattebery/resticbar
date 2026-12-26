// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ResticBarCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "ResticBarCore", targets: ["ResticBarCore"]),
    ],
    targets: [
        .target(name: "ResticBarCore"),
        .testTarget(
            name: "ResticBarCoreTests",
            dependencies: ["ResticBarCore"],
            resources: [.copy("Fixtures"), .copy("fake-restic")]
        ),
    ]
)
