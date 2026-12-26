@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainEmbed
import XCTest

/// Base for framework tests: a fresh temporary directory per test, removed afterwards.
class Base: XCTestCase {
    var tmp = ""

    override func setUpWithError() throws {
        tmp = Files.join(NSTemporaryDirectory(), "swilchain-test-\(randomHex(6))")
        try Files.mkdir(tmp)
        tmp = Files.resolve(tmp)
        addTeardownBlock { [tmp] in try FileManager.default.removeItem(atPath: tmp) }
    }
}

/// A value that a test's @Sendable closures (fetchers, transports, nodes, callbacks) update and the test reads afterwards.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withValue(_ edit: (inout T) -> Void) { lock.withLock { edit(&value) } }
    var v: T {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Deterministic stand-in for the Core ML model: one dimension per concept, so synonyms land on the same axis.
struct ConceptEmbedder: Embedder {
    var id = "concept-1"
    static let concepts: [[String]] = [["save", "saving", "persist", "persistence", "progress", "checkpoint"], ["buy", "purchase", "storekit", "payment", "checkout"],
                                       ["crash", "exception", "abort", "fault"], ["wombat"]]
    func embed(_ text: String, query: Bool) -> [Float]? {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        var v = ConceptEmbedder.concepts.map { Float(words.intersection($0).count) }
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return nil }
        v = v.map { $0 / norm }
        return v
    }
}

/// Replays scripted assistant replies in order (the last one repeats) and records each request. `stops` says why the first replies
/// ended, where that is not the usual reason. `stream` sends a reply's text word by word before its completion.
struct ScriptedLLM: LLM {
    let id = "test:scripted"
    let replies: [Message], stops: [StopReason]
    let requests = Locked<[CompletionRequest]>([])
    init(_ replies: [Message], stops: [StopReason] = []) {
        self.replies = replies
        self.stops = stops
    }

    /// A reply in text.
    static func say(_ text: String) -> Message { Message(role: .assistant, content: [.text(text)]) }
    /// A reply that calls tools, with ids c1, c2, … in order.
    static func call(_ calls: (String, JSON)...) -> Message {
        Message(role: .assistant, content: [], toolCalls: calls.enumerated().map { ToolCall(id: "c\($0.offset + 1)", name: $0.element.0, arguments: $0.element.1) })
    }

    func complete(_ request: CompletionRequest) async throws -> Completion {
        var n = 0
        requests.withValue { n = $0.count; $0.append(request) }
        let m = replies[min(n, replies.count - 1)]
        let stop = stops.indices.contains(n) ? stops[n] : m.toolCalls.isEmpty ? .endTurn : .toolUse
        return Completion(message: m, stopReason: stop, usage: Usage(input: 1, output: 1), model: id)
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error> {
        AsyncThrowingStream { c in
            Task {
                do {
                    let done = try await complete(request)
                    let words = done.message.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined().split(separator: " ")
                    for (i, w) in words.enumerated() { c.yield(.textDelta((i == 0 ? "" : " ") + w)) }
                    c.yield(.done(done))
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
        }
    }
}

/// The text of each tool result message in a request, in order.
func toolResults(_ r: CompletionRequest) -> [String] {
    r.messages.filter { $0.role == .tool }.map { m in m.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined() }
}

/// A model whose first streamed call sends `prefix` and then fails with a transient transport error (a broken stream); every
/// later streamed call, and every `complete`, answers `reply`, streamed as one text delta per word.
struct PrefixThenFailLLM: LLM {
    let id = "test:prefix-then-fail"
    let prefix: String, reply: String
    let streams = Locked(0)

    func complete(_ request: CompletionRequest) async throws -> Completion {
        Completion(message: Message(role: .assistant, content: [.text(reply)]), stopReason: .endTurn, usage: Usage(), model: id)
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error> {
        var n = 0
        streams.withValue { $0 += 1; n = $0 }
        return AsyncThrowingStream { [prefix, reply] c in
            if n == 1 {
                c.yield(.textDelta(prefix))
                c.finish(throwing: SwilError.transport("\(id): the stream broke"))
                return
            }
            for (i, w) in reply.split(separator: " ").enumerated() { c.yield(.textDelta((i == 0 ? "" : " ") + w)) }
            c.yield(.done(Completion(message: Message(role: .assistant, content: [.text(reply)]), stopReason: .endTurn, usage: Usage(), model: id)))
            c.finish()
        }
    }
}

/// A model that implements only `complete`, answering `reply`, so it streams through the default `LLM.stream`: no text, one `done`.
struct DoneOnlyLLM: LLM {
    let id = "test:done-only"
    let reply: String
    func complete(_ request: CompletionRequest) async throws -> Completion {
        Completion(message: Message(role: .assistant, content: [.text(reply)]), stopReason: .endTurn, usage: Usage(), model: id)
    }
}

/// A one-shot event a test waits for, at most `seconds`; `wait` reports whether it happened.
actor Event {
    private var fired = false
    private var waiters: [Int: CheckedContinuation<Bool, Never>] = [:]
    private var next = 0
    func fire() {
        fired = true
        for w in waiters.values { w.resume(returning: true) }
        waiters = [:]
    }
    func wait(seconds: Double = 5) async -> Bool {
        if fired { return true }
        next += 1
        let id = next
        Task { try? await Task.sleep(for: .seconds(seconds)); self.expire(id) }
        return await withCheckedContinuation { waiters[id] = $0 }
    }
    private func expire(_ id: Int) { waiters.removeValue(forKey: id)?.resume(returning: false) }
}

/// Suspends until the calling task is cancelled (at most 5 seconds) and reports whether it was.
func untilCancelled() async -> Bool {
    let e = Event()
    return await withTaskCancellationHandler { await e.wait() } onCancel: { Task { await e.fire() } }
}

/// Events as the lines that a CLI prints.
func jsonl(_ events: [JSON]) -> [String] { events.map { $0.dump() } }
