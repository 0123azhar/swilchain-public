import Foundation
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainTrace

/// The tip tool's arguments: the model sees their schema, and the tool gets them decoded.
struct TipArguments: ToolArguments {
    var bill: Double
    var percent: Int?
    var people: Int?
    static let argumentInfo: [String: ArgumentInfo] = [
        "bill": "The bill before the tip",
        "percent": .init("Tip percentage; 15 when not given", range: 0...100),
        "people": .init("People splitting the bill; 1 when not given", range: 1...50),
    ]
}

/// A chat session: each line is one streamed turn in the same thread, so the assistant remembers what was said. `write` gets
/// each answer once, followed by a newline, and `progress` the text of the model call in progress (see ``show(_:write:progress:)``).
/// The conversation is kept in SQLite at `databasePath`. Failed model calls are retried, and every turn is logged to the unified
/// log and traced as signposts.
///
/// From a terminal: `try await chat(AnyIterator { readLine() }, databasePath: path, using: model) { print($0, terminator: "") }`.
func chat(_ lines: some Sequence<String>, databasePath: String, using model: any LLM, write: (String) -> Void,
          progress: (String) -> Void = { _ in }) async throws {
    let database = SQLiteDatabase(path: { databasePath }) { connection in
        guard connection.exec("CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT)") else { throw SwilError.runtime(connection.errorMessage) }
    }
    let tip = TypedTool(name: "tip", description: "Work out a tip and each person's share", hints: ToolHints(readOnly: true)) { (a: TipArguments) in
        let total = a.bill * (1 + Double(a.percent ?? 15) / 100)
        return "OK: tip \(String(format: "%.2f", total - a.bill)), each pays \(String(format: "%.2f", total / Double(a.people ?? 1)))"
    }
    let assistant = try await ToolAgent(name: "assistant", llm: model) {
        Instructions("You are a helpful assistant. Use tip for any tip or bill split.")
        tip
        History(KVConversationMemory(store: database, prefix: "chat."))
        RetryPolicy()
        LoggingMiddleware()
        Tracing(OSLogTracer())
    }
    for line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
        _ = try await show(assistant.stream(AgentInput(text: line, thread: "chat")), write: write, progress: progress)
    }
}

/// Shows one streamed turn and returns its output. `write` gets the answer once, from `.done`: it is what `respond` returns,
/// after output guardrails, even when the model sent no text deltas or the guardrails rewrote them. `progress` gets the whole
/// provisional text of the model call in progress each time it changes, and "" when it is void: at the next step (after tool
/// calls, or when a failed call is retried), at the answer, and when the turn throws. A display that can replace text shows
/// it in place and swaps it for the answer; an append-only one, such as a terminal, leaves `progress` out.
func show(_ events: AsyncThrowingStream<AgentEvent, Error>, write: (String) -> Void, progress: (String) -> Void = { _ in }) async throws -> AgentOutput {
    var draft = ""
    func set(_ text: String) {
        guard text != draft else { return }
        draft = text
        progress(text)
    }
    defer { set("") }                // a turn that throws or is cancelled leaves no provisional text
    for try await event in events {
        switch event {
        case .step: set("")
        case .textDelta(let text): set(draft + text)
        case .done(let output):
            set("")
            write(output.text + "\n")
            return output
        case .toolCall, .toolResult: continue
        }
    }
    throw CancellationError()       // the consumer's task was cancelled: the stream ended without `.done`
}
