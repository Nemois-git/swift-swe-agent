// swift-tools-version: 6.1
// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import PackageDescription

let package = Package(
    name: "swift-swe-agent",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SwiftSWEAgent", targets: ["SwiftSWEAgent"]),
        .library(name: "SwiftSWEAgentTools", targets: ["SwiftSWEAgentTools"]),
        .library(name: "SwiftSWEAgentEnvironments", targets: ["SwiftSWEAgentEnvironments"]),
        .library(name: "SwiftSWEAgentProviders", targets: ["SwiftSWEAgentProviders"]),
        .library(name: "SwiftSWEAgentPlugins", targets: ["SwiftSWEAgentPlugins"]),
        .library(name: "SwiftSWEAgentRun", targets: ["SwiftSWEAgentRun"]),
        .executable(name: "mini", targets: ["MiniCLI"]),
        .executable(name: "mini-extra", targets: ["MiniExtraCLI"]),
        .executable(name: "mini-hello-world", targets: ["MiniHelloWorldCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.4.1")
    ],
    targets: [
        .target(name: "SwiftSWEAgent"),
        .target(name: "SwiftSWEAgentTools", dependencies: ["SwiftSWEAgent"]),
        .target(name: "SwiftSWEAgentEnvironments", dependencies: ["SwiftSWEAgent"]),
        .target(name: "SwiftSWEAgentProviders", dependencies: ["SwiftSWEAgent", "SwiftSWEAgentTools"]),
        .target(name: "SwiftSWEAgentPlugins", dependencies: ["SwiftSWEAgent"]),
        .target(
            name: "SwiftSWEAgentRun",
            dependencies: [
                .byName(name: "SwiftSWEAgent"),
                .product(name: "Yams", package: "Yams"),
            ],
            resources: [.copy("Resources/config")]
        ),
        .executableTarget(name: "MiniCLI", dependencies: ["SwiftSWEAgent", "SwiftSWEAgentTools", "SwiftSWEAgentEnvironments", "SwiftSWEAgentProviders", "SwiftSWEAgentPlugins", "SwiftSWEAgentRun"]),
        .executableTarget(name: "MiniExtraCLI", dependencies: ["SwiftSWEAgent", "SwiftSWEAgentTools", "SwiftSWEAgentEnvironments", "SwiftSWEAgentProviders", "SwiftSWEAgentPlugins", "SwiftSWEAgentRun"]),
        .executableTarget(name: "MiniHelloWorldCLI", dependencies: ["SwiftSWEAgent", "SwiftSWEAgentTools", "SwiftSWEAgentEnvironments", "SwiftSWEAgentProviders", "SwiftSWEAgentRun"]),
        .testTarget(name: "SwiftSWEAgentTests", dependencies: ["SwiftSWEAgent", "SwiftSWEAgentTools", "SwiftSWEAgentEnvironments", "SwiftSWEAgentProviders", "SwiftSWEAgentPlugins", "SwiftSWEAgentRun"]),
        .testTarget(name: "SwiftSWEAgentCoreOnlyTests", dependencies: ["SwiftSWEAgent"]),
    ]
)
