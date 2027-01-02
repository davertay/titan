// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Core",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "ClientProtocol", targets: ["ClientProtocol"]),
    .library(name: "Core", targets: ["Core"]),
    .library(name: "DaemonClient", targets: ["DaemonClient"]),
    .library(name: "DaemonEvents", targets: ["DaemonEvents"]),
    .library(name: "DaemonSync", targets: ["DaemonSync"]),
    .library(name: "JSONCoding", targets: ["JSONCoding"]),
    .library(name: "WorkflowDatabase", targets: ["WorkflowDatabase"]),
  ],
  dependencies: [
    .package(url: "https://github.com/pointfreeco/sqlite-data.git", exact: "1.13.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies.git", exact: "1.12.0"),
    .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0"),
  ],
  targets: [
    .target(
      name: "ClientProtocol",
      dependencies: ["JSONCoding"]
    ),
    .testTarget(
      name: "ClientProtocolTests",
      dependencies: [
        "ClientProtocol",
        "JSONCoding",
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),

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

    .target(
      name: "DaemonClient",
      dependencies: [
        "ClientProtocol",
        "DaemonEvents",
        "JSONCoding",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "DaemonClientTests",
      dependencies: [
        "ClientProtocol",
        "DaemonClient",
        "DaemonEvents",
        "JSONCoding",
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),

    .target(
      name: "DaemonEvents",
      dependencies: [
        "ClientProtocol",
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),

    .target(
      name: "DaemonSync",
      dependencies: [
        "ClientProtocol",
        "DaemonClient",
        "DaemonEvents",
        "WorkflowDatabase",
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),
    .testTarget(
      name: "DaemonSyncTests",
      dependencies: [
        "ClientProtocol",
        "DaemonClient",
        "DaemonEvents",
        "DaemonSync",
        "WorkflowDatabase",
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),

    .target(name: "JSONCoding"),
    .testTarget(
      name: "JSONCodingTests",
      dependencies: [
        "JSONCoding",
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),

    .target(
      name: "WorkflowDatabase",
      dependencies: [
        "DaemonEvents",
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
