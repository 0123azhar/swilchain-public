# SwilChain

**AI agents in Swift, for Mac and iPhone apps.** Give a model tools, knowledge and memory, follow every step it takes, and test it like the rest of
your code. It works with Apple's on-device model, with Claude, with OpenAI-compatible servers and, on a Mac, with Claude Code, Codex and
Gemini. It has no dependencies and is MIT licensed.

- **Take what you need.** Thirteen small libraries, each behind a protocol: change the model, the store or the search without touching the rest.
- **Swift all the way.** Swift 6 with strict concurrency. A tool is a function with a `Decodable` type, and cancelling a task ends the turn.
- **Made for debugging.** Record a run, ask why the agent called that tool and what it cost, and keep the recording as a test.

It is what [Azarga](https://github.com/0123azhar/azarga), an autonomous studio for Apple apps, is built on.

## Your first agent

This one runs on the device: no account, no key, no network. It needs macOS 26 or iOS 26 with Apple Intelligence.

```swift
import SwilChainAgents
import SwilChainCore
import SwilChainFoundationModels

struct Order: ToolArguments {
    var number: Int
    static let argumentInfo: [String: ArgumentInfo] = ["number": "The order number"]
}

let status = TypedTool(name: "order_status", description: "Looks up where an order is") { (order: Order) in
    "OK: order \(order.number) has left the warehouse and arrives on Tuesday"
}

let agent = ToolAgent(name: "support", llm: FoundationModelsLLM(), tools: [status])
print(try await agent.respond(AgentInput(text: "Where is my order 1042?", thread: "chat-1")).text)
```

The model reads the question, calls `order_status` with `1042` and answers with what your function returned. In an app, put the last line in a
`Task` and show `text`. `agent.stream(…)` reports the turn while it goes on: its steps, the text and the tool calls.

For a hosted model, change one line (product `SwilChainHTTP`):

```swift
let claude = HTTPLLM.claude("claude-opus-5-6")      // its key: the Keychain entry with the account "anthropic"
let local = HTTPLLM.local("llama3.2")               // Ollama; for LM Studio or llama.cpp add server:
```

With Claude, the reasoning between two tool calls is kept, as Anthropic asks for, and the part of a conversation that repeats is cached, so a long turn
costs a fraction. Any other server that speaks one of the two formats works with `HTTPLLM(api:model:endpoint:)`. Never ship your own key inside an app:
let the app talk to a server of yours that adds it.

## See it as an app

<img src="docs/pictures/assistant.png" width="240" align="right" alt="A shopping list on an iPhone: the request to add milk and eggs and to take the bread off, the four tool calls of the model, its answer, and the changed list">

Clone this repository, open [Examples/Assistant.swiftpm](Examples/Assistant.swiftpm) in Xcode, choose an iPhone or a simulator and press Run.

It is a shopping list that you talk to. Apple's model runs on the device, calls two functions of the app, and every call is on the screen. The agent
belongs to the app's view model, its tools change the list there, and the conversation is still known after a restart. All of it is in
[one file](Examples/Assistant.swiftpm/Sources/AssistantApp.swift).

Without Apple Intelligence a small script plays the model, so it runs everywhere.

<br clear="right">

## Install

In Xcode, **File › Add Package Dependencies…** with `https://github.com/0123azhar/swilchain-public`, or in a `Package.swift`:

```swift
// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MyAgent",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [.package(url: "https://github.com/0123azhar/swilchain-public.git", .upToNextMinor(from: "0.4.8"))],
    targets: [
        .executableTarget(name: "MyAgent", dependencies: [
            .product(name: "SwilChainCore", package: "swilchain-public"),
            .product(name: "SwilChainAgents", package: "swilchain-public"),
        ])
    ]
)
```

You need Swift 6.0 or later, and macOS 14 or iOS 17 as the lowest version of your app. The latest release is **0.4.8**; iOS comes with the one after
it, and until then with the branch `main`. Name every product that you import, and `platforms:`: without it SwiftPM assumes an older system and
refuses the products.

## An agent from its parts

List what an agent consists of, as you would list views in SwiftUI. `if`, `for` and `if #available` work inside:

```swift
let researcher = try await ToolAgent(name: "researcher", llm: claude) {
    Instructions("You are a researcher. Cite sources as [n].")
    MCPServer("files", command: "npx", arguments: ["-y", "@modelcontextprotocol/server-filesystem", docs])
    Retrieval(index, scopes: ["papers"])
    History(conversations)
    SubAgent(coder, description: "Writes and explains Swift code.")
    RetryPolicy()
    Tracing(OSLogTracer())
}
let reply = try await researcher.respond(AgentInput(text: "How does the cache evict?", thread: "t-42"))
```

What does not fit together fails here and not in the middle of a conversation: a server that does not start, two tools with one name.

| You want | You use |
| --- | --- |
| Tools from your own functions | `TypedTool`, `FunctionTool`; several calls of one reply run side by side |
| Tools that others have made | `MCPServer` (Model Context Protocol, over stdio or HTTP), and `MCPToolServer` to offer yours |
| Answers from your documents | `Retrieval` over SQLite: keywords, and meaning with a Core ML model |
| A conversation that goes on | `History`, kept in SQLite |
| Limits on what goes in and out | `Guardrail`s for the input, each tool call and its answer, and the output |
| Retries, logging, your own hooks | Middleware around every model and tool call: `RetryPolicy`, `LoggingMiddleware`, `Hooks` |
| Longer work with steps and approvals | `StateGraph` with checkpoints: it goes on after a restart where it was |
| Agents that work together | `SubAgent`, `Router`, and `SwilChainA2A` between machines |
| To see what happened | Spans for SQLite, Instruments (`OSLogTracer`) or any OpenTelemetry backend, with tokens and costs |

## Test it like the rest of your app

`MockLLM` plays a model from a script, so that a test needs no network and always ends the same way:

```swift
let model = MockLLM([.toolCall("order_status", ["number": 1042]), .text("It arrives on Tuesday.")])
let agent = ToolAgent(name: "support", llm: model, tools: [status])
let reply = try await agent.respond(AgentInput(text: "Where is my order 1042?", thread: "test"))
XCTAssertEqual(reply.text, "It arrives on Tuesday.")
```

When a real run went wrong, record it: `let out = try await capture.run { try await agent.respond(input) }` with a `CaptureSession`. Choose an event and
ask the recording for `why(id)`, its causes back to the question, and for `cost(id)`. Save it as JSON and check it in a test with `CaptureExpectations`:
how often a tool ran, how many retries, which result. A recording holds no prompts, arguments or answers unless you allow it by name.

## The libraries

| Products | For | iPhone and iPad |
| --- | --- | --- |
| SwilChainCore, SwilChainAgents | Messages, tools, the builder, guardrails, middleware; tool agents, routers, state graphs | Yes |
| SwilChainFoundationModels | Apple's on-device model (macOS 26 and iOS 26 or later) | Yes |
| SwilChainHTTP | Claude and OpenAI-compatible models over HTTP; a small HTTP server | Yes |
| SwilChainStore, SwilChainTrace | SQLite, checkpoints of graphs; spans to SQLite, OSLog or OpenTelemetry | Yes |
| SwilChainRAG, SwilChainEmbed, SwilChainMemory | Search in documents, Core ML embeddings, conversations and notes | Yes |
| SwilChainMCP, SwilChainA2A | Tool servers and their clients; agents on other machines | Yes; a tool server that is started as a program needs a Mac |
| SwilChainBackends | Claude Code, Codex and Gemini CLI as models | On a Mac: iOS lets no app start a program |
| SwilChainTools | A tool registry and web tools; files, a terminal and a sandbox for coding agents | The registry and web tools; the rest needs a Mac |

Examples: [streamed chat](Examples/Chat.swift), [tool agent](Examples/ToolAgent.swift), [several agents](Examples/Declarative.swift),
[questions about documents](Examples/RAG.swift), [MCP server](Examples/MCP.swift), [agents on two machines](Examples/A2A.swift) and
[explaining a tool retry](Examples/BuildLogDiagnostics.swift). They are part of the tests, so they work.

The documentation is in the code: in Xcode, choose the scheme **SwilChainCore** and **Product › Build Documentation**.

## Can I build on it?

- **Versions.** It is a 0.x release: a new minor version can change the interface, a patch version does not. `.upToNextMinor` keeps you on the safe
  side, and the [changelog](CHANGELOG.md) names the changes that break code. Coming from 0.2.0, see
  [how to upgrade](CHANGELOG.md#upgrading-from-020).
- **Tests.** About 400 tests, on macOS and on an iPhone simulator, with warnings as errors. They make no network or model calls. A version
  gets its tag only after they have passed, together with a build of a separate client package and a comparison of the public interface with the version
  before.
- **Your data.** No telemetry and no account. The framework contacts what you give it: the address of your model, your tool servers, and the web only
  when you offer an agent the web tools.
- **Security.** Reports go through [SECURITY.md](SECURITY.md). The licence is [MIT](LICENSE), also for commercial apps.

Questions and ideas are welcome as [issues](https://github.com/0123azhar/swilchain-public/issues), and changes as pull requests:
[CONTRIBUTING.md](CONTRIBUTING.md) has the few rules and the one command that checks everything.
