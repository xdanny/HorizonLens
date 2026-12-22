// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HorizonLens",
    defaultLocalization: "en",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "HorizonLensCore", targets: ["HorizonLensCore"]),
        .library(name: "HorizonLensProviders", targets: ["HorizonLensProviders"]),
        .library(name: "HorizonLensServices", targets: ["HorizonLensServices"]),
        .executable(name: "HorizonLensApp", targets: ["HorizonLensApp"])
    ],
    targets: [
        .target(
            name: "HorizonLensCore",
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "HorizonLensProviders",
            dependencies: ["HorizonLensCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "HorizonLensServices",
            dependencies: ["HorizonLensCore", "HorizonLensProviders"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "HorizonLensCoreTests",
            dependencies: ["HorizonLensCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "HorizonLensProviderTests",
            dependencies: ["HorizonLensCore", "HorizonLensProviders"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "HorizonLensServiceTests",
            dependencies: ["HorizonLensCore", "HorizonLensProviders", "HorizonLensServices"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "HorizonLensApp",
            dependencies: ["HorizonLensCore", "HorizonLensProviders", "HorizonLensServices"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "HorizonLensAppTests",
            dependencies: ["HorizonLensApp", "HorizonLensCore", "HorizonLensProviders", "HorizonLensServices"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
