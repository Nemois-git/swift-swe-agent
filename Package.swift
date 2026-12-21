// swift-tools-version: 6.1
// Copyright (c) 2025 Kilian A. Lieret and Carlos E. Jimenez
// Copyright (c) 2026 Jeongcheol Kim
// Licensed under the MIT License (SPDX-License-Identifier: MIT).

import PackageDescription

let package = Package(
    name: "mini-swe-agent",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MiniSWEAgent", targets: ["MiniSWEAgent"]),
        .library(name: "MiniSWEAgentTools", targets: ["MiniSWEAgentTools"]),
        .library(name: "MiniSWEAgentEnvironments", targets: ["MiniSWEAgentEnvironments"]),
        .library(name: "MiniSWEAgentProviders", targets: ["MiniSWEAgentProviders"]),
        .library(name: "MiniSWEAgentRun", targets: ["MiniSWEAgentRun"]),
        .executable(name: "mini", targets: ["MiniCLI"]),
        .executable(name: "mini-extra", targets: ["MiniExtraCLI"]),
        .executable(name: "mini-hello-world", targets: ["MiniHelloWorldCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.4.1")
    ],
    targets: [
        .target(name: "MiniSWEAgent"),
        .target(name: "MiniSWEAgentTools", dependencies: ["MiniSWEAgent"]),
        .target(name: "MiniSWEAgentEnvironments", dependencies: ["MiniSWEAgent"]),
        .target(name: "MiniSWEAgentProviders", dependencies: ["MiniSWEAgent", "MiniSWEAgentTools"]),
        .target(
            name: "MiniSWEAgentRun",
            dependencies: [
                .byName(name: "MiniSWEAgent"),
                .product(name: "Yams", package: "Yams"),
            ],
            resources: [.copy("Resources/config")]
        ),
        .executableTarget(name: "MiniCLI", dependencies: ["MiniSWEAgent", "MiniSWEAgentTools", "MiniSWEAgentEnvironments", "MiniSWEAgentProviders", "MiniSWEAgentRun"]),
        .executableTarget(name: "MiniExtraCLI", dependencies: ["MiniSWEAgent", "MiniSWEAgentTools", "MiniSWEAgentEnvironments", "MiniSWEAgentProviders", "MiniSWEAgentRun"]),
        .executableTarget(name: "MiniHelloWorldCLI", dependencies: ["MiniSWEAgent", "MiniSWEAgentTools", "MiniSWEAgentEnvironments", "MiniSWEAgentProviders", "MiniSWEAgentRun"]),
        .testTarget(name: "MiniSWEAgentTests", dependencies: ["MiniSWEAgent", "MiniSWEAgentTools", "MiniSWEAgentEnvironments", "MiniSWEAgentProviders", "MiniSWEAgentRun"]),
        .testTarget(name: "MiniSWEAgentCoreOnlyTests", dependencies: ["MiniSWEAgent"]),
    ]
)
