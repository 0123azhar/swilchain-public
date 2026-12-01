# SwilChain

SwilChain is a protocol-based Swift agent framework for macOS 14 and later: models, agent backends, tools, MCP, retrieval,
memory, tracing, state graphs and A2A. Each concept is its own library product behind a protocol, so any piece can be swapped.
It is the framework azarga's Studio is built on.

Development stops when every founding principle has been verified for the documented scope. The same
[completion rule](AGENTS.md#when-development-stops) applies to maintainers, contributors and coding agents.

## Use it

Swift tools 6.0 or later; apps deploy to macOS 14 and later. MIT licensed ([LICENSE](LICENSE)); see [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md). SwiftPM names the package after the last part
of its URL, so products use `package: "swilchain-public"`.

The latest release is **0.4.0**. Your package must target macOS 14 or later: without `platforms:`, SwiftPM assumes an older
macOS and refuses SwilChain's products. `platforms:` goes after `name:` and before `dependencies:`. Name every product you
import. A complete `Package.swift`:

```swift
// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MyAgent",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/0123azhar/swilchain-public.git", .upToNextMinor(from: "0.4.0"))],
    targets: [
        .executableTarget(name: "MyAgent", dependencies: [
            .product(name: "SwilChainCore", package: "swilchain-public"),
            .product(name: "SwilChainAgents", package: "swilchain-public"),
        ])
    ]
)
```

A tool agent with an offline fixture model, so it runs without a key or network. It prints `2 + 3 = 5`:

```swift
import SwilChainCore
import SwilChainAgents

/// Asks for the `add` tool once, then answers with its result.
struct FixtureLLM: LLM {
    var id: String { "fixture:add" }
    func complete(_ request: CompletionRequest) async throws -> Completion {
        let message: Message
        if let result = request.messages.last, result.role == .tool, case .text(let sum)? = result.content.first {
            message = Message(role: .assistant, content: [.text("2 + 3 = \(sum)")])
        } else {
            message = Message(role: .assistant, content: [],
                              toolCalls: [ToolCall(id: "call-1", name: "add", arguments: ["a": 2, "b": 3])])
        }
        return Completion(message: message, stopReason: message.toolCalls.isEmpty ? .endTurn : .toolUse, usage: Usage(), model: id)
    }
}

let add = FunctionTool(name: "add", desc: "Adds two integers.",
                       params: [ToolParam(name: "a", type: "integer", range: -1000...1000),
                                ToolParam(name: "b", type: "integer", range: -1000...1000)]) { args in
    String(args["a"].int + args["b"].int)
}
let agent = ToolAgent(name: "calculator", llm: FixtureLLM(), tools: [add])
print(try await agent.respond(AgentInput(text: "What is 2 + 3?", thread: "t-1")).text)
```

Swap `FixtureLLM()` for `HTTPLLM` (product SwilChainHTTP) to call a real model.

Upgrading from 0.2.0? See [Upgrading from 0.2.0](CHANGELOG.md#upgrading-from-020) in the changelog.

### Declarative agents

The sample below also needs the products SwilChainHTTP and SwilChainMCP, and you supply `model`, `url`, `docs`, `index`,
`conversations` and `coder`.

Describe an agent by listing its parts; each module contributes its own components:

```swift
let researcher = try await ToolAgent(name: "researcher", llm: HTTPLLM(api: .anthropic, model: model, endpoint: url, keychainAccount: "anthropic")) {
    Instructions("You are a researcher. Cite sources as [n].")
    MCPServer("files", command: "npx", arguments: ["-y", "@modelcontextprotocol/server-filesystem", docs])
    Retrieval(index, scopes: ["papers"])
    History(conversations)
    SubAgent(coder, description: "Writes and explains Swift code.")
}
let reply = try await researcher.respond(AgentInput(text: "How does the cache evict?", thread: "t-42"))
```

Building fails early (a server that does not start, duplicate tool names), `if`/`for`/`if #available` work inside the block,
and your own components compose like SwiftUI views. See the DocC article *Declarative agents*. `ToolAgent(name:llm:tools:settings:…)`
still takes the same parts directly.

Guardrails listed in the block check the input, each tool call and tool answer, and the output. `agent.stream(input)` reports a
turn as it runs (steps, text, tool calls and answers), and the tool calls of one model reply run in parallel.

Middleware hooks into every model and tool call, for retries (`RetryPolicy`), logging (`LoggingMiddleware`) or your own `Hooks`.
`TypedTool` takes a `Decodable` argument type and derives the schema the model sees. Each turn, model call and tool call is a span
for SQLite, the unified log and Instruments (`OSLogTracer`), or any OpenTelemetry backend (`OpenTelemetryTracer`). `MockLLM`
replays scripted replies in tests.

To debug a run, capture it: `let out = try await capture.run { try await agent.respond(input) }` with a `CaptureSession`. Select an
event, ask `artifact.why(id)` (its recorded causes back to the turn), `successors(of:)`, `cost(id)` and `findings`, then save
`artifact.jsonData()` and assert on the decoded file in a test with `CaptureExpectations` (execution counts, retry budgets,
results, findings; an absence over incomplete evidence fails as insufficient evidence). Names are aliased and no prompts, arguments,
results or errors are kept unless you declare names safe. `ToolRetryPolicy` retries a listed read-only tool that throws
`RetryableToolError`. See the Diagnostics article in SwilChainCore's documentation.

### Products and examples

| Products | Use |
| --- | --- |
| SwilChainCore, SwilChainHTTP | Messages, tools, model protocols, the declarative builder and HTTP completion adapters |
| SwilChainFoundationModels | Apple's on-device model as an `LLM` (macOS 26 and later; empty with older SDKs) |
| SwilChainAgents, SwilChainBackends | Tool loops, routing, checkpointed graphs and CLI backend adapters |
| SwilChainStore, SwilChainTrace | SQLite storage and graph checkpoints; spans to SQLite, OSLog or OpenTelemetry |
| SwilChainRAG, SwilChainEmbed, SwilChainMemory | Scoped retrieval, optional Core ML embeddings and conversation history |
| SwilChainTools, SwilChainMCP, SwilChainA2A | Workspace tools, MCP clients (stdio, Streamable HTTP) and servers, and remote agents |

Examples: [streamed chat](Examples/Chat.swift), [tool agent](Examples/ToolAgent.swift), [multi-agent researcher](Examples/Declarative.swift), [RAG Q&A](Examples/RAG.swift),
[MCP server](Examples/MCP.swift), [A2A conversation](Examples/A2A.swift) and [explaining a tool retry](Examples/BuildLogDiagnostics.swift). In Xcode, open the package, select the **SwilChainCore** scheme and choose
**Product → Build Documentation**. Changes are in the [changelog](CHANGELOG.md).

## Verify the framework

`swift test` runs the examples (against a fixture model, a temporary SQLite index and loopback HTTP), the module tests and
`FrameworkRulesTests`. Module tests live in `Tests/SwilChainTests/<Module>/`, one file per unit; `Examples`, `FrameworkRules`,
`ThreadBound` and the shared `Support.swift` sit at the top. A behaviour only the framework implements is tested here, not in Studio. To verify Studio against this checkout, set `SWILCHAIN_PATH` to this checkout when building Studio.

This repository was extracted from game-producer (`studio/swilchain`, commit `d0c11db`) with its history from the first
framework step (`fw/00-guards`). Earlier history of the code that moved here is in that repository.
