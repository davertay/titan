// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Features",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Design", targets: ["Design"]),
        .library(name: "App", targets: ["App"]),
    ],
    dependencies: [
        .package(path: "../core"),
        .package(url: "https://github.com/pointfreeco/swift-dependencies.git", exact: "1.12.0"),
        .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0"),
    ],
    targets: [
        // MARK: - Design
        .target(
            name: "Design"
        ),
        .testTarget(
            name: "DesignTests",
            dependencies: [
                "Design",
            ]
        ),

        // MARK: - App
        .target(
            name: "App",
            dependencies: [
                "Design",
                .product(name: "Core", package: "core"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ]
        ),
        .testTarget(
            name: "AppTests",
            dependencies: [
                "App",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "CustomDump", package: "swift-custom-dump"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
