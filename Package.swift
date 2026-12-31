// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AchirdNotch",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "AchirdCore"),
        .executableTarget(
            name: "AchirdNotch",
            dependencies: ["AchirdCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(name: "AchirdCoreTests", dependencies: ["AchirdCore"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
