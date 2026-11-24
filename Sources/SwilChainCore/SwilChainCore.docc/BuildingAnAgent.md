# Building an agent

Choose the SwiftPM products your application needs and inject their dependencies when constructing an agent.

## Make a model call

Link `SwilChainCore` and `SwilChainHTTP` to send messages to an Anthropic Messages or OpenAI-compatible Chat Completions endpoint. Supply the complete endpoint URL and a model served by that endpoint. For authenticated endpoints, pass a Keychain account containing the API credential.

```swift
import Foundation
import SwilChainCore
import SwilChainHTTP

func ask(_ question: String, endpoint: URL, model: String) async throws -> Message {
    let llm = HTTPLLM(api: .openAI, model: model, endpoint: endpoint)
    let request = CompletionRequest(messages: [Message(role: .user, content: [.text(question)])])
    return try await llm.complete(request).message
}
```

## Add tools and knowledge

Link `SwilChainAgents` and pass your model and an array of ``Tool`` values to `ToolAgent`. Its `respond(_:)` method runs the requested tools and sends their results back to the model. Set `maxSteps` in the agent's settings to bound the number of model calls per turn.

For Q&A over your own documents, create a `SQLiteDatabase` from `SwilChainStore` with a file path owned by your application. In its preparation closure, execute `SQLiteRetriever.ddl` from `SwilChainRAG` and check for errors. Ingest with a stable source identifier and a scope. Pass the retriever to the agent and include that scope in its settings. Search works with SQLite FTS5 alone. Supply an ``Embedder`` to add vector ranking.

## Choose a transport

To serve tools, pass a `ToolRegistry` from `SwilChainTools` to a `MCPToolServer` from `SwilChainMCP`. Call `serve()` for stdio or `listen` for an HTTP listener. To serve an agent, pass it and its discovery card to `A2AServer` from `SwilChainA2A`. A peer can discover the card, construct an `A2AClient`, and use `A2ARemoteAgent` to send further turns on the same thread. Retain the listener while serving and call `cancel()` to stop accepting connections.

Await the ordinary protocol methods from tasks. Use the synchronous protocol variants for work that must stay on one thread, such as a SQLite transaction. ``Blocking`` provides the bridge when implementing adapters for blocking code.
