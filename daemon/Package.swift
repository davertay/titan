// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Daemon",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "HostProtocol", targets: ["HostProtocol"])
  ],
  dependencies: [
    .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0")
  ],
  targets: [
    .target(name: "HostProtocol"),
    .testTarget(
      name: "HostProtocolTests",
      dependencies: [
        "HostProtocol",
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
