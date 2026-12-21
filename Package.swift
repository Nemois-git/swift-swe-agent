// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "mini-swe-agent",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MiniSWEAgent", targets: ["MiniSWEAgent"]),
        .library(name: "MiniSWEAgentProviders", targets: ["MiniSWEAgentProviders"]),
        .executable(name: "mini", targets: ["MiniCLI"]),
        .executable(name: "mini-extra", targets: ["MiniExtraCLI"]),
        .executable(name: "mini-hello-world", targets: ["MiniHelloWorldCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.3")
    ],
    targets: [
        .target(
            name: "MiniSWEAgent",
            dependencies: [.product(name: "Yams", package: "Yams")],
            resources: [.copy("Resources/config")]
        ),
        .target(name: "MiniSWEAgentProviders", dependencies: ["MiniSWEAgent"]),
        .executableTarget(name: "MiniCLI", dependencies: ["MiniSWEAgent", "MiniSWEAgentProviders"]),
        .executableTarget(name: "MiniExtraCLI", dependencies: ["MiniSWEAgent", "MiniSWEAgentProviders"]),
        .executableTarget(name: "MiniHelloWorldCLI", dependencies: ["MiniSWEAgent", "MiniSWEAgentProviders"]),
        .testTarget(name: "MiniSWEAgentTests", dependencies: ["MiniSWEAgent", "MiniSWEAgentProviders"]),
        .testTarget(name: "MiniSWEAgentCoreOnlyTests", dependencies: ["MiniSWEAgent"]),
    ]
)
