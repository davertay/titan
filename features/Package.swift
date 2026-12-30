// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Features",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "App", targets: ["App"])
  ],
  dependencies: [
    .package(path: "../core"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies.git", exact: "1.12.0"),
    .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0"),
  ],
  targets: [

    .target(
      name: "App",
      dependencies: [
        "Design",
        "PreviewHarness",
        .product(name: "Core", package: "core"),
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "AppTests",
      dependencies: [
        "App",
        "PreviewHarness",
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),

    .target(
      name: "Design"
    ),
    .testTarget(
      name: "DesignTests",
      dependencies: [
        "Design"
      ]
    ),

    .target(
      name: "PreviewHarness"
    ),
    .testTarget(
      name: "PreviewHarnessTests",
      dependencies: [
        "PreviewHarness"
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
