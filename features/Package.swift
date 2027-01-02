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
    .package(url: "https://github.com/pointfreeco/sqlite-data.git", exact: "1.13.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies.git", exact: "1.12.0"),
    .package(url: "https://github.com/pointfreeco/swift-custom-dump.git", exact: "1.5.0"),
  ],
  targets: [

    .target(
      name: "App",
      dependencies: [
        "CampaignDashboard",
        "Design",
        "NewCampaign",
        "NewWorkflow",
        "PreviewHarness",
        "WorkflowCard",
        "WorkflowDashboard",
        "WorkflowDesigner",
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
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),

    .target(
      name: "CampaignDashboard",
      dependencies: [
        "Design",
        "WindowData",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "CampaignDashboardTests",
      dependencies: [
        "CampaignDashboard",
        "WindowData",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),

    .target(
      name: "Design",
      dependencies: [
        .product(name: "WorkflowDatabase", package: "core")
      ]
    ),
    .testTarget(
      name: "DesignTests",
      dependencies: [
        "Design"
      ]
    ),

    .target(
      name: "DraftForm",
      dependencies: [
        "Design"
      ]
    ),

    .target(
      name: "NewCampaign",
      dependencies: [
        "Design",
        "DraftForm",
        "WindowData",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "NewCampaignTests",
      dependencies: [
        "Design",
        "DraftForm",
        "NewCampaign",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),

    .target(
      name: "NewWorkflow",
      dependencies: [
        "Design",
        "DraftForm",
        "WindowData",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),
    .testTarget(
      name: "NewWorkflowTests",
      dependencies: [
        "Design",
        "DraftForm",
        "NewWorkflow",
        "WindowData",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),

    .target(
      name: "PreviewHarness",
      dependencies: [
        .product(name: "Dependencies", package: "swift-dependencies")
      ]
    ),
    .testTarget(
      name: "PreviewHarnessTests",
      dependencies: [
        "PreviewHarness"
      ]
    ),

    .target(
      name: "WindowData",
      dependencies: [
        .product(name: "WorkflowDatabase", package: "core")
      ]
    ),

    .target(
      name: "WorkflowCard",
      dependencies: [
        "Design",
        "WindowData",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "WorkflowCardTests",
      dependencies: [
        "Design",
        "WindowData",
        "WorkflowCard",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),

    .target(
      name: "WorkflowDashboard",
      dependencies: [
        "Design",
        "WindowData",
        "WorkflowCard",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),
    .testTarget(
      name: "WorkflowDashboardTests",
      dependencies: [
        "WindowData",
        "WorkflowCard",
        "WorkflowDashboard",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),

    .target(
      name: "WorkflowDesigner",
      dependencies: [
        "Design",
        "WindowData",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),
    .testTarget(
      name: "WorkflowDesignerTests",
      dependencies: [
        "WindowData",
        "WorkflowDesigner",
        .product(name: "WorkflowDatabase", package: "core"),
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
        .product(name: "SQLiteData", package: "sqlite-data"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
