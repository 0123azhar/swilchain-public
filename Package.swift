// swift-tools-version:6.0
import PackageDescription

let frameworkTargets: [Target] = [
    .target(name: "SwilChainCore", swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainStore", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v6)], linkerSettings: [.linkedLibrary("sqlite3")]),
    .target(name: "SwilChainTrace", dependencies: ["SwilChainCore", "SwilChainStore"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainBackends", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainTools", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainHTTP", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainMCP", dependencies: ["SwilChainCore", "SwilChainTools", "SwilChainHTTP"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainEmbed", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainRAG", dependencies: ["SwilChainCore", "SwilChainStore"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainMemory", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainAgents", dependencies: ["SwilChainCore", "SwilChainBackends"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainA2A", dependencies: ["SwilChainCore", "SwilChainHTTP", "SwilChainAgents"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(name: "SwilChainFoundationModels", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
]

let package = Package(
    name: "SwilChain",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: frameworkTargets.map { .library(name: $0.name, targets: [$0.name]) },
    targets: frameworkTargets + [
        .target(name: "Examples", dependencies: ["SwilChainCore", "SwilChainAgents", "SwilChainStore", "SwilChainRAG", "SwilChainMemory",
                                                 "SwilChainTrace", "SwilChainTools", "SwilChainMCP", "SwilChainHTTP", "SwilChainA2A"],
                path: "Examples", exclude: ["Assistant.swiftpm"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "SwilChainTests", dependencies: ["Examples"] + frameworkTargets.map { .target(name: $0.name) }),
    ],
    swiftLanguageModes: [.v5]
)
