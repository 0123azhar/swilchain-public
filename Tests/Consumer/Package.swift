// swift-tools-version:6.0
// A client of SwilChain that uses its products the way a consumer does: plain imports, no @testable or @_spi, Swift 6 mode.
// `Smoke` checks a few public entry points; `Bench` times retrieval and trace draining; `ConsumerTests` runs the documented
// diagnostics example as an ordinary XCTest. Run them with `scripts/check.sh smoke`.
// SWILCHAIN_PATH selects the SwilChain checkout (default: this repository). Its folder must be named swilchain-public.
import PackageDescription

let swilchain = Context.environment["SWILCHAIN_PATH"] ?? "../.."
let products = ["SwilChainA2A", "SwilChainAgents", "SwilChainBackends", "SwilChainCore", "SwilChainEmbed", "SwilChainFoundationModels",
                "SwilChainHTTP", "SwilChainMCP", "SwilChainMemory", "SwilChainRAG", "SwilChainStore", "SwilChainTools", "SwilChainTrace"]

let package = Package(
    name: "SwilChainConsumer",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: swilchain)],
    targets: [
        .executableTarget(name: "Smoke", dependencies: products.map { .product(name: $0, package: "swilchain-public") }),
        .executableTarget(name: "Bench", dependencies: ["SwilChainCore", "SwilChainRAG", "SwilChainStore", "SwilChainTrace"]
            .map { .product(name: $0, package: "swilchain-public") }),
        .testTarget(name: "ConsumerTests", dependencies: ["SwilChainCore", "SwilChainAgents"].map { .product(name: $0, package: "swilchain-public") }),
    ]
)
