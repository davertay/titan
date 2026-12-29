// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Core", targets: ["Core"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-dependencies.git", exact: "1.12.0"),
        .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0"),
    ],
    targets: [
        .target(
            name: "Core",
            dependencies: [
                .product(name: "Dependencies", package: "swift-dependencies"),
            ]
        ),
        .testTarget(
            name: "CoreTests",
            dependencies: [
                "Core",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "CustomDump", package: "swift-custom-dump"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
