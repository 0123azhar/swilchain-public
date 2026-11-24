# SwilChain

SwilChain is a protocol-based Swift agent framework for macOS 14 and later: models, agent backends, tools, MCP, retrieval,
memory, tracing, state graphs and A2A. Each concept is its own library product behind a protocol, so any piece can be swapped.
It is the framework azarga's Studio is built on.

## Use it

Swift tools 6.0 or later. MIT licensed ([LICENSE](LICENSE)); see [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md). SwiftPM names the package after the last part
of its URL, so products use `package: "swilchain-public"`.

```swift
dependencies: [.package(url: "https://github.com/0123azhar/swilchain-public.git", .upToNextMinor(from: "0.2.0"))],
targets: [
    .executableTarget(name: "MyAgent", dependencies: [
        .product(name: "SwilChainCore", package: "swilchain-public"),
        .product(name: "SwilChainAgents", package: "swilchain-public"),
        .product(name: "SwilChainHTTP", package: "swilchain-public"),
    ])
]
```

Pass an `HTTPLLM` or your own `LLM` to `ToolAgent`, then await `respond(_:)` with a message and conversation thread.

| Products | Use |
| --- | --- |
| SwilChainCore, SwilChainHTTP | Messages, tools, model protocols and HTTP completion adapters |
| SwilChainAgents, SwilChainBackends | Tool loops, routing, checkpointed graphs and CLI backend adapters |
| SwilChainStore, SwilChainTrace | SQLite storage, graph checkpoints and spans |
| SwilChainRAG, SwilChainEmbed, SwilChainMemory | Scoped retrieval, optional Core ML embeddings and conversation history |
| SwilChainTools, SwilChainMCP, SwilChainA2A | Workspace tools, MCP clients and servers, and remote agent conversations |

Examples: [tool agent](Examples/ToolAgent.swift), [RAG Q&A](Examples/RAG.swift), [MCP server](Examples/MCP.swift) and
[A2A conversation](Examples/A2A.swift). In Xcode, open the package, select the **SwilChainCore** scheme and choose
**Product → Build Documentation**. Changes are in the [changelog](CHANGELOG.md).

## Develop

`swift test` runs the examples (against a fixture model, a temporary SQLite index and loopback HTTP), the module tests and
`FrameworkRulesTests`. Module tests live in `Tests/SwilChainTests/<Module>/`, one file per unit; `Examples`, `FrameworkRules`,
`ThreadBound` and the shared `Support.swift` sit at the top. A behaviour only the framework implements is tested here, not in Studio. To work on SwilChain and Studio together, set `SWILCHAIN_PATH` to this checkout when building Studio.

This repository was extracted from game-producer (`studio/swilchain`, commit `d0c11db`) with its history from the first
framework step (`fw/00-guards`). Earlier history of the code that moved here is in that repository.
