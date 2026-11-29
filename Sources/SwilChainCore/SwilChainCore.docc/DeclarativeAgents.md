# Declarative agents

List what an agent is made of, and let the framework wire it together.

## Overview

An ``AgentBuilder`` closure lists an agent's components: its instructions, tools, knowledge and settings. Each module adds
components for its own concept, so you import only what you list. `ToolAgent` in `SwilChainAgents` builds itself from them:

```swift
import SwilChainCore
import SwilChainAgents
import SwilChainMCP
import SwilChainHTTP

let claude = HTTPLLM(api: .anthropic, model: model, endpoint: messagesURL, keychainAccount: "anthropic")

let coder = try await ToolAgent(name: "coder", llm: claude) {
    Instructions("You write and explain Swift code.")
    workspaceTools                      // a ToolRegistry, or any Tool values
}

let researcher = try await ToolAgent(name: "researcher", llm: claude) {
    Instructions("You are a researcher. Cite sources as [n].")
    MCPServer("files", command: "npx", arguments: ["-y", "@modelcontextprotocol/server-filesystem", docs])
    Retrieval(index, scopes: ["papers"], k: 6)
    Recall(lessons, scope: "research")
    History(conversations)
    SubAgent(coder, description: "Writes and explains Swift code.")
    Limits(maxSteps: 12)
}

let answer = try await researcher.respond(AgentInput(text: "How does the cache evict?", thread: "t-42"))
```

Building runs each component in order and throws on failure, so an agent that builds can run: an MCP server that does not
start, a remote agent that cannot be discovered, two tools with one name, or a second ``Retrieval``.

## Components

| Component | Module | Adds |
| --- | --- | --- |
| ``Instructions`` | SwilChainCore | System instructions; several are joined in order |
| Any ``Tool``, `[any Tool]` or `ToolRegistry` | SwilChainCore, SwilChainTools | Tools offered to the model |
| ``Retrieval`` | SwilChainCore | Cited passages from a ``Retriever`` for each turn |
| ``Recall`` | SwilChainCore | Long-term ``Memory`` recalled for each turn |
| ``History`` | SwilChainCore | Per-thread ``ConversationMemory`` |
| ``ModelSettings``, ``Limits`` | SwilChainCore | Model, effort, tokens, temperature; steps and tool-result size |
| ``Tracing`` | SwilChainCore | Spans for each tool call |
| `SubAgent` | SwilChainAgents | Another agent as a tool |
| `MCPServer` | SwilChainMCP | An MCP server's tools, over stdio or Streamable HTTP |
| `RemoteAgent` | SwilChainA2A | A remote A2A agent as a tool, optionally discovered from its card |

Lists grow and later settings replace earlier ones. `if`, `if let`, `switch`, `for` and `if #available` work as in any Swift
block. In a file that also imports FoundationModels, write `SwilChainCore.Instructions`, because that module has an
`Instructions` type too.

## Write your own component

A composite component lists other components in its ``AgentComponent/body``, the way a SwiftUI view lists views:

```swift
struct ResearchKit: AgentComponent {
    let index: any Retriever
    var body: some AgentComponent {
        Instructions("Cite every source you use as [n].")
        Retrieval(index, scopes: ["papers"])
    }
}
```

A primitive component implements ``AgentComponent/apply(to:)`` instead. It edits the ``AgentConfiguration`` directly, may
`await` (to connect to a service, for example), and throws to fail the build. Another agent type can build itself from the
same components with ``AgentConfiguration/build(_:)``.

## Agents that call agents

`SubAgent` offers an agent to the model as a tool that takes a `message`. The sub-agent's thread is the caller's thread plus
`/<name>`, so a sub-agent with ``History`` keeps one conversation for each conversation of its caller. Each turn of a
`ToolAgent` sets ``AgentContext/current``, and a call nested deeper than `maxDepth` agents (4 by default) answers `FAIL`
instead of running. Agents that call each other therefore stop.

## On-device models

`FoundationModelsLLM` in `SwilChainFoundationModels` runs Apple's on-device model (macOS 26 and later) behind the same ``LLM``
protocol. It supports tools and structured output, so it can replace a hosted model in any agent:

```swift
if #available(macOS 26.0, *) {
    let local = try await ToolAgent(name: "offline", llm: FoundationModelsLLM()) {
        Instructions("Answer from the notes.")
        Retrieval(notes)
    }
}
```
