// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Daemon",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "HostProtocol", targets: ["HostProtocol"])
  ],
  dependencies: [
    .package(path: "../core"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    .package(url: "https://github.com/apple/swift-log.git", exact: "1.18.0"),
    .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", exact: "2.30.0"),
    .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", exact: "2.8.2"),
    .package(url: "https://github.com/pointfreeco/sqlite-data.git", exact: "1.13.0"),
    .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies.git", exact: "1.12.0"),
    .package(url: "https://github.com/pointfreeco/xctest-dynamic-overlay", exact: "1.13.1"),
    .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", exact: "2.13.0"),
  ],
  targets: [
    .target(
      name: "HostProtocol",
      dependencies: [
        .product(name: "JSONCoding", package: "core")
      ]
    ),
    .testTarget(
      name: "HostProtocolTests",
      dependencies: [
        "HostProtocol",
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "JSONCoding", package: "core"),
      ]
    ),

    .target(
      name: "DaemonStore",
      dependencies: [
        "HostProtocol",
        .product(name: "ClientProtocol", package: "core"),
        .product(name: "DaemonEvents", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "IssueReporting", package: "xctest-dynamic-overlay"),
        .product(name: "JSONCoding", package: "core"),
        .product(name: "SQLiteData", package: "sqlite-data"),
        .product(name: "WorkflowDatabase", package: "core"),
      ]
    ),
    .testTarget(
      name: "DaemonStoreTests",
      dependencies: [
        "DaemonStore",
        "HostProtocol",
        .product(name: "ClientProtocol", package: "core"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DaemonEvents", package: "core"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "JSONCoding", package: "core"),
        .product(name: "SQLiteData", package: "sqlite-data"),
        .product(name: "WorkflowDatabase", package: "core"),
      ]
    ),

    .target(
      name: "TitanDaemon",
      dependencies: [
        "DaemonStore",
        "HostProtocol",
        .product(name: "ClientProtocol", package: "core"),
        .product(name: "DaemonEvents", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "HummingbirdCore", package: "hummingbird"),
        .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
        .product(name: "IssueReporting", package: "xctest-dynamic-overlay"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "NIOWebSocket", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "WorkflowDatabase", package: "core"),
      ]
    ),
    .executableTarget(
      name: "titand",
      dependencies: [
        "DaemonStore",
        "TitanDaemon",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "ClientProtocol", package: "core"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "UnixSignals", package: "swift-service-lifecycle"),
      ]
    ),
    .executableTarget(
      name: "titanctl",
      dependencies: [
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "ClientProtocol", package: "core"),
        .product(name: "DaemonClient", package: "core"),
      ]
    ),
    .testTarget(
      name: "TitanDaemonTests",
      dependencies: [
        "DaemonStore",
        "HostProtocol",
        "TitanDaemon",
        "titanctl",
        "titand",
        .product(name: "ClientProtocol", package: "core"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DaemonEvents", package: "core"),
        .product(name: "DaemonSync", package: "core"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "JSONCoding", package: "core"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
