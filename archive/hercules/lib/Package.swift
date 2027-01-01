// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "HerculesApp",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HerculesApp", targets: ["HerculesApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/sqlite-data", exact: "1.13.0"),
        .package(url: "https://github.com/pointfreeco/swift-clocks", exact: "1.1.1"),
        .package(url: "https://github.com/pointfreeco/swift-custom-dump", exact: "1.7.3"),
        .package(url: "https://github.com/pointfreeco/swift-dependencies", exact: "1.17.2"),
        .package(url: "https://github.com/pointfreeco/swift-structured-queries", exact: "0.39.2"),
        .package(url: "https://github.com/swiftlang/swift-subprocess", exact: "1.0.3"),
        // 0.12.1 plus modelcontextprotocol/swift-sdk#276, which decodes object-valued
        // `experimental` client capabilities. Without it Codex's MCP `initialize` fails and
        // Hercules's MCP servers never start. Return to a release once one includes the fix.
        .package(url: "https://github.com/nstrm/swift-sdk", revision: "6f02d8e7b5c0795698f5a90366f2081ebc91530d"),
        // 0.5.0 plus davertay/textual#1, which derives each layer's content in `body` instead of
        // `@State` refreshed by `onChange`/`task(id:)`. SwiftUI runs those at most once per frame,
        // so a streamed reply could stay stuck on an earlier chunk. Return to a release once one
        // includes the fix.
        .package(url: "https://github.com/davertay/textual", revision: "7defa7665c49265a04b7c07e62771a74ef5c76b2"),
    ],
    targets: [
        .target(
            name: "ACP",
            dependencies: [
                .product(name: "Subprocess", package: "swift-subprocess"),
            ]
        ),
        .testTarget(
            name: "ACPTests",
            dependencies: [
                "ACP",
                // Not imported: depending on it builds the fake agent the tests launch.
                "FakeACPAgent",
            ],
            resources: [
                .copy("Scripts"),
            ]
        ),
        .executableTarget(
            name: "FakeACPAgent",
            dependencies: [
                "ACP",
            ],
            exclude: [
                "README.md",
            ]
        ),
        .target(
            name: "Agent",
            dependencies: [
                "ACP",
                "Skills",
                "Store",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "DependenciesMacros", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ],
            resources: [
                .copy("Resources"),
            ]
        ),
        .testTarget(
            name: "AgentTests",
            dependencies: [
                "ACP",
                "Agent",
                // Not imported: depending on it builds the fake agent the Agent profile Tests launch.
                "FakeACPAgent",
                "Skills",
                "Store",
                .product(name: "Clocks", package: "swift-clocks"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ],
            resources: [
                .copy("Fixtures"),
            ]
        ),
        .target(
            name: "Allocate",
            dependencies: [
                "Agent",
                "Chat",
                "DAGGraphUI",
                "Skills",
                "Store",
                "UISupport",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "AllocateTests",
            dependencies: [
                "Allocate",
                "Agent",
                "Chat",
                "DAGGraphUI",
                "Skills",
                "Store",
                .product(name: "CustomDump", package: "swift-custom-dump"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "AppSettings",
            dependencies: [
                "Agent",
                "PullRequests",
                "Store",
                "UISupport",
                .product(name: "Dependencies", package: "swift-dependencies"),
            ]
        ),
        .testTarget(
            name: "AppSettingsTests",
            dependencies: [
                "AppSettings",
                "Agent",
                "PullRequests",
                "Store",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
            ]
        ),
        .target(
            name: "Chat",
            dependencies: [
                "ACP",
                "Agent",
                "DAGGraphUI",
                "Skills",
                "Store",
                "UISupport",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "ChatTests",
            dependencies: [
                "Chat",
                "Agent",
                "DAGGraphUI",
                "IssueMCP",
                "Skills",
                "Store",
                "UISupport",
                .product(name: "Clocks", package: "swift-clocks"),
                .product(name: "CustomDump", package: "swift-custom-dump"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "Design",
            dependencies: [
                "Agent",
                "Chat",
                "Skills",
                "Store",
                "UISupport",
                "Worktree",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "DesignTests",
            dependencies: [
                "Design",
                "Skills",
                "Store",
                "Worktree",
                .product(name: "CustomDump", package: "swift-custom-dump"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "HerculesApp",
            dependencies: [
                "Agent",
                "Allocate",
                "AppSettings",
                "DAGGraphUI",
                "Design",
                "Execute",
                "IssueGraph",
                "IssueMCP",
                "PullRequests",
                "Store",
                "TestChat",
                "UISupport",
                "Validate",
                "WorkflowContainer",
            ]
        ),
        .testTarget(
            name: "HerculesAppTests",
            dependencies: [
                "HerculesApp",
            ]
        ),
        .target(
            name: "IssueMCP",
            dependencies: [
                "Agent",
                "Skills",
                "Store",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "IssueMCPTests",
            dependencies: [
                "IssueMCP",
                "Agent",
                "Store",
                .product(name: "CustomDump", package: "swift-custom-dump"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "DAGGraphUI",
            dependencies: [
                "IssueGraph",
                "Store",
                .product(name: "Dependencies", package: "swift-dependencies"),
            ]
        ),
        .testTarget(
            name: "DAGGraphUITests",
            dependencies: [
                "DAGGraphUI",
            ]
        ),
        .target(
            name: "Execute",
            dependencies: [
                "Agent",
                "Chat",
                "DAGGraphUI",
                "IssueGraph",
                "Skills",
                "Store",
                "UISupport",
                "Worktree",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "ExecuteTests",
            dependencies: [
                "Execute",
                "Agent",
                "Chat",
                "IssueGraph",
                "Skills",
                "Store",
                "Worktree",
                .product(name: "Clocks", package: "swift-clocks"),
                .product(name: "CustomDump", package: "swift-custom-dump"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "IssueGraph"
        ),
        .testTarget(
            name: "IssueGraphTests",
            dependencies: [
                "IssueGraph",
            ]
        ),
        .target(
            name: "PullRequests",
            dependencies: [
                "Agent",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "DependenciesMacros", package: "swift-dependencies"),
                .product(name: "Subprocess", package: "swift-subprocess"),
            ]
        ),
        .testTarget(
            name: "PullRequestsTests",
            dependencies: [
                "PullRequests",
                "Agent",
                .product(name: "Dependencies", package: "swift-dependencies"),
            ]
        ),
        .target(
            name: "Skills",
            resources: [
                .copy("Resources"),
            ]
        ),
        .testTarget(
            name: "SkillsTests",
            dependencies: [
                "Skills",
            ]
        ),
        .target(
            name: "UISupport",
            dependencies: [
                .product(name: "Textual", package: "textual"),
            ]
        ),
        .testTarget(
            name: "UISupportTests",
            dependencies: [
                "UISupport",
            ]
        ),
        .target(
            name: "Store",
            dependencies: [
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
                .product(name: "StructuredQueries", package: "swift-structured-queries"),
            ]
        ),
        .testTarget(
            name: "StoreTests",
            dependencies: [
                "Store",
                .product(name: "CustomDump", package: "swift-custom-dump"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "TestChat",
            dependencies: [
                "Agent",
                "Chat",
                "Store",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "TestChatTests",
            dependencies: [
                "TestChat",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "Validate",
            dependencies: [
                "Agent",
                "Chat",
                "DAGGraphUI",
                "PullRequests",
                "Skills",
                "Store",
                "UISupport",
                "Worktree",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "ValidateTests",
            dependencies: [
                "Validate",
                "Agent",
                "Chat",
                "IssueMCP",
                "PullRequests",
                "Skills",
                "Store",
                "Worktree",
                .product(name: "Clocks", package: "swift-clocks"),
                .product(name: "CustomDump", package: "swift-custom-dump"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .target(
            name: "Worktree",
            dependencies: [
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "DependenciesMacros", package: "swift-dependencies"),
            ]
        ),
        .testTarget(
            name: "WorktreeTests",
            dependencies: [
                "Worktree",
            ]
        ),
        .target(
            name: "WorkflowContainer",
            dependencies: [
                "Agent",
                "Allocate",
                "Design",
                "Execute",
                "PullRequests",
                "Store",
                "UISupport",
                "Validate",
                "Worktree",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
        .testTarget(
            name: "WorkflowContainerTests",
            dependencies: [
                "WorkflowContainer",
                "Worktree",
                "Agent",
                "Allocate",
                "Chat",
                "Design",
                "Execute",
                "PullRequests",
                "Store",
                "Validate",
                .product(name: "Clocks", package: "swift-clocks"),
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SQLiteData", package: "sqlite-data"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
