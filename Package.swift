// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskBop",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DiskBop", targets: ["DiskBop"]),
        .executable(name: "DiskBopAgent", targets: ["DiskBopAgent"]),
        .library(name: "DiskBopCore", targets: ["DiskBopCore"]),
        .library(name: "DiskBopKit", targets: ["DiskBopKit"]),
    ],
    targets: [
        .target(
            name: "DiskBopCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // The app itself. A library rather than the executable, so its views
        // can be rendered off screen and checked — see ScreenshotTests.
        .target(
            name: "DiskBopKit",
            dependencies: ["DiskBopCore"],
            // The mascot travels with the library rather than the app bundle,
            // so the screens render the same way in a test as they do on a
            // Mac — a picture that is missing from the check is not a check.
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v6)],
            // Disk discovery and the media probe; both are system frameworks
            // that SwiftPM does not link from an `import` alone.
            linkerSettings: [
                .linkedFramework("DiskArbitration"),
                .linkedFramework("IOKit"),
            ]
        ),
        .executableTarget(
            name: "DiskBop",
            dependencies: ["DiskBopKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // The background agent's loop. A library rather than the executable
        // for the same reason DiskBopKit is one: this is the part of DiskBop
        // that runs for hours with nobody looking at it, so it has to be
        // possible to drive it from a test. Deliberately not a product —
        // nothing outside this package has any business with it.
        .target(
            name: "DiskBopAgentCore",
            dependencies: ["DiskBopCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // The agent itself: construct the loop and run the queue. DiskBopCore
        // only underneath, and that is the point — no window, no views and
        // nothing that could open a connection. A process that keeps indexes
        // current while nobody is looking should be checkable at a glance,
        // and `otool -L` is the check.
        .executableTarget(
            name: "DiskBopAgent",
            dependencies: ["DiskBopAgentCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Fixture trees, shared by both test targets. Deliberately not a
        // product: nothing ships it, and nothing but a test should build one.
        .target(
            name: "DiskBopFixtures",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "DiskBopKitTests",
            dependencies: ["DiskBopKit", "DiskBopCore", "DiskBopFixtures"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "DiskBopAgentCoreTests",
            dependencies: ["DiskBopAgentCore", "DiskBopCore", "DiskBopFixtures"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "DiskBopCoreTests",
            dependencies: ["DiskBopCore", "DiskBopFixtures"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
