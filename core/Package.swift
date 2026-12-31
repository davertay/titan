// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Core",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "Core", targets: ["Core"]),
    .library(name: "HostProtocol", targets: ["HostProtocol"]),
    .library(name: "WorkflowDatabase", targets: ["WorkflowDatabase"]),
  ],
  dependencies: [
    .package(url: "https://github.com/pointfreeco/sqlite-data.git", exact: "1.13.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies.git", exact: "1.12.0"),
    .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0"),
  ],
  targets: [
    .target(
      name: "Core",
      dependencies: [
        .product(name: "Dependencies", package: "swift-dependencies")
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

    .target(name: "HostProtocol"),
    .testTarget(
      name: "HostProtocolTests",
      dependencies: [
        "HostProtocol",
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),

    .target(
      name: "WorkflowDatabase",
      dependencies: [
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),
    .testTarget(
      name: "WorkflowDatabaseTests",
      dependencies: [
        "WorkflowDatabase",
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
