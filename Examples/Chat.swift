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

/// A chat session: each line is one streamed turn in the same thread, so the assistant remembers what was said, and its text
/// is written as it arrives. The conversation is kept in SQLite at `databasePath`. Failed model calls are retried, and every
/// turn is logged to the unified log and traced as signposts.
///
/// From a terminal: `try await chat(AnyIterator { readLine() }, databasePath: path, using: model) { print($0, terminator: "") }`.
func chat(_ lines: some Sequence<String>, databasePath: String, using model: any LLM, write: (String) -> Void) async throws {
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
        for try await event in assistant.stream(AgentInput(text: line, thread: "chat")) {
            switch event {
            case .textDelta(let text): write(text)
            case .done: write("\n")
            default: continue
            }
        }
    }
}
