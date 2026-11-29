# SwilChain changelog

## 0.3.0

- Streaming agent turns: `Agent.stream(_:)` returns `AsyncThrowingStream<AgentEvent, Error>` with `.step`, `.textDelta`,
  `.toolCall`, `.toolResult` and a final `.done(AgentOutput)`. `ToolAgent` streams each model call through `LLM.stream`,
  `RouterAgent` forwards the chosen agent's events, and any other agent gets a default stream with one `.done`. Stopping
  iteration cancels the turn, and `ToolAgent` checks for cancellation before each model call.
- Guardrails: a `Guardrail` checks a turn's input, each tool call before it runs, each tool answer before the model reads it,
  and the output, and allows, rewrites or blocks (`GuardrailCheck`, `GuardrailStage`, `GuardrailVerdict`). A blocked input or
  output throws `GuardrailBlocked` and the turn is not added to the history; a blocked tool call or answer becomes the tool's
  `FAIL` answer. Guardrails run in order and fail closed: one that throws fails the turn. `FunctionGuardrail` wraps a closure
  and `RedactingGuardrail` replaces secrets that `Redactor` recognises. Pass them as `ToolAgent(guardrails:)` or list them in
  an `@AgentBuilder` block (`AgentConfiguration.guardrails`).
- Parallel tool calls: the tool calls of one model reply run at the same time, up to `ToolAgent.Settings.parallelToolCalls`
  (default 4) or `Limits(parallelToolCalls:)`, and their answers reach the model in call order. Synchronous tools still run
  on the agent's queue, which is serial by default, so they keep running one at a time unless the queue is concurrent.
- Declarative agents: list an agent's parts in an `@AgentBuilder` closure, `try await ToolAgent(name:llm:) { … }`. Core adds
  `AgentComponent`, `AgentConfiguration` and the components `Instructions`, `ModelSettings`, `Limits`, `Retrieval`, `Recall`,
  `History` and `Tracing`. Any `Tool`, `[any Tool]` or `ToolRegistry` can be listed directly. `SubAgent` (SwilChainAgents),
  `MCPServer` (SwilChainMCP) and `RemoteAgent` (SwilChainA2A) add other agents, MCP servers and A2A agents. `if`, `for`,
  `switch` and `if #available` work in the block, and custom components compose through `body`. Building fails on a component
  error, duplicate or empty tool names, or a second `Retrieval`, `Recall`, `History` or `Tracing`.
- `AgentTool` offers any `Agent` as a tool. The sub-agent's thread is the caller's thread plus `/<name>`, and calls nested more
  than `maxDepth` (4) agents deep answer `FAIL`. `AgentContext.current` (a task-local that `ToolAgent` sets for each turn) tells
  async tools which agent, thread and depth called them.
- New product `SwilChainFoundationModels`: `FoundationModelsLLM` runs Apple's on-device model (macOS 26 and later) as an `LLM`,
  with tools and structured output. It is weak-linked, and with an SDK that has no FoundationModels the module is empty.
- `MCPClient(_:client:url:headers:)` speaks MCP's Streamable HTTP transport. It accepts JSON and SSE replies, echoes
  `Mcp-Session-Id`, and starts a new session when the server answers 404.
- `ToolAgent.Settings` gains `temperature`.
- Fix: an `A2AServer` listening on port 0 advertised port 0 in its card; the card now names the port it got.

- Middleware: an `AgentMiddleware` runs `beforeLLM`, `afterLLM`, `beforeTool`, `afterTool` and `onError` around each model call
  and tool call of a `ToolAgent`. Middleware runs in the order listed and before the guardrails, so a guardrail still has the
  last word. A hook that throws fails the turn. `Hooks` wraps closures. `RetryPolicy` retries transient model failures
  (dropped connections, broken streams, HTTP 408, 409, 429 and 5xx) with exponential backoff, and `LoggingMiddleware` logs to
  the unified log. List middleware in an `@AgentBuilder` block (`AgentConfiguration.middleware`) or pass
  `ToolAgent(middleware:)`.
- Tracing: `ToolAgent` now also records each turn (an `agent` span) and each model call (an `llm` span, with model, usage and
  cost), and its tool spans nest under their turn. Code that reads spans by kind should filter on `tool`. New in
  SwilChainTrace: `OSLogTracer` writes spans to the unified log and as signpost intervals for Instruments.
  `OpenTelemetryTracer` exports them over OTLP/HTTP (JSON) with the OpenTelemetry GenAI attributes, in batches, with a bounded
  queue (`dropped`, `flush()`). `NoopTracer`'s async spans no longer leave the calling task.
- Typed tools: `TypedTool` decodes its arguments into a `ToolArguments` type and offers the model the schema derived from it.
  `ArgumentInfo` adds descriptions and bounds, and arguments that do not decode are a `FAIL` answer that names the field.
  `JSONSchema(for:)` derives the schema of any `Decodable` type. No macro and no dependency.
- Testing: `MockLLM` replays scripted replies (text, tool calls, failures, closures), records each request and streams text word
  by word.
- Errors and cancellation: a turn that runs out of steps throws `StepLimitExceeded` instead of `SwilError.runtime`, with the
  same text. A cancelled turn throws `CancellationError`, even when its model call then failed, and is never retried.
- Examples and docs: `Examples/Chat.swift` is a streamed chat with history, a typed tool, retries, logging and signposts. New
  DocC articles cover middleware, retries and cancellation, typed tools and testing agents, and SwilChainTrace has a landing
  page.
- CI: a pull request gets a report of public API changes since the latest release, and a plain semver tag whose build passes
  publishes a GitHub release from its section of this changelog.

## 0.2.0

- First public release, from a fresh source snapshot of `0.1.1`. The API and behaviour are unchanged.
- The repository is `github.com/0123azhar/swilchain-public`, so the SwiftPM package identity is now `swilchain-public`. Depend on
  `.package(url: "https://github.com/0123azhar/swilchain-public.git", .upToNextMinor(from: "0.2.0"))` and name products with `package: "swilchain-public"`.
- Adds the MIT `LICENSE`, `CONTRIBUTING.md` and `SECURITY.md`. Earlier private history and tags are not published.

## 0.1.1

- `Sh.run` waits for a termination signal instead of `Process.waitUntilExit()`, which polled the run loop and added about 60 ms to every short command (25 short runs: 1.74 s → 0.03 s).
- `JSON.parse` refuses anything after the value: `{"a":1}}` and `[1] x` parsed as `null` because the `nil` in a ternary became `JSON.null`. It also refuses nesting deeper than `JSON.maxDepth` (256) instead of overflowing the stack on hostile input such as 1 MB of `[`.
- `HTTPServer.query` drops an empty name (`=x`) instead of reading it as the name `x`.
- Tests are grouped by module under `Tests/SwilChainTests/<Module>/`, one file per unit, with new process, JSON, query and retry-matrix tests.

## 0.1.0

Initial SwiftPM release for macOS 14 and later, as the standalone package `SwilChain` (identity `swilchain`).

- Compose agents from model completions, tools, conversation memory and scoped retrieval. Route between agents or checkpoint a state graph in memory or SQLite.
- Stream Anthropic Messages and OpenAI-compatible Chat Completions over HTTP, or host a Claude Code, Codex, Gemini or simulated CLI backend.
- Index documents with SQLite FTS5 and optionally fuse keyword results with Core ML embeddings. Record agent and tool spans with SQLite tracing.
- Publish and consume MCP tools over the supported transports. Serve A2A agents over HTTP and use remote agents as local agents or tools.
- Each of the twelve framework modules has its own library product. The package includes a DocC guide and four tested examples.
- Internals shared with first-party clients are SPI (`@_spi(Internal)`), outside the public API and documentation.
