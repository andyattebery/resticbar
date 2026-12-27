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
        // One C function, for the tests alone: Swift can't call open_dprotected_np.
        .target(name: "CProtectedFile"),
        .testTarget(
            name: "ResticBarCoreTests",
            dependencies: ["ResticBarCore", "CProtectedFile"],
            resources: [.copy("Fixtures"), .copy("fake-restic")]
        ),
    ]
)
