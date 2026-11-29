// A scripted model for tests: it answers each call with the next scripted reply and records every request, so a test drives an
// agent through tool calls, failures and streaming without a provider.
import Foundation

/// An ``LLM`` that answers with scripted replies, in order, and records each request.
///
/// ```swift
/// let model = MockLLM([.toolCall("add", ["a": 2, "b": 3]), .text("5")])
/// let agent = ToolAgent(name: "calc", llm: model, tools: [add])
/// let reply = try await agent.respond(AgentInput(text: "What is 2 + 3?", thread: "t"))
/// let sent = await model.requests        // what the agent sent, call by call
/// ```
///
/// A call after the last reply throws ``SwilError/value(_:)``. ``stream(_:)`` sends a text reply word by word, then each tool
/// call as one fragment, the usage and the completion.
public actor MockLLM: LLM {
    /// One scripted answer.
    public enum Reply: Sendable {
        /// Answer in text.
        case text(String)
        /// Ask for these tools. A call with an empty id gets `call_<n>_<i>`: call `n` of the model, tool `i` of the reply.
        case toolCalls([ToolCall])
        /// Answer with this message.
        case message(Message)
        /// Throw this error.
        case failure(any Error)
        /// Answer with what the closure returns for the request.
        case respond(@Sendable (CompletionRequest) async throws -> Message)

        /// Ask for one tool.
        public static func toolCall(_ name: String, _ arguments: JSON = [:], id: String = "") -> Reply {
            .toolCalls([ToolCall(id: id, name: name, arguments: arguments)])
        }
    }

    public nonisolated let id: String
    /// Every request received, in order, including those that were answered with a failure.
    public private(set) var requests: [CompletionRequest] = []
    private var replies: [Reply]
    private var next = 0
    private let usage: Usage

    /// Answers with `replies` in order, each reporting `usage`.
    public init(_ replies: [Reply], id: String = "mock:model", usage: Usage = Usage()) {
        self.replies = replies
        self.id = id
        self.usage = usage
    }

    /// Replies not used yet.
    public var remaining: Int { replies.count - next }

    /// Adds replies after the scripted ones.
    public func append(_ more: Reply...) { replies += more }

    public func complete(_ request: CompletionRequest) async throws -> Completion {
        let n = requests.count
        requests.append(request)
        guard next < replies.count else { throw SwilError.value("\(id): no reply scripted for call \(n + 1) (\(replies.count) scripted)") }
        let reply = replies[next]
        next += 1
        let message: Message
        switch reply {
        case .text(let t): message = Message(role: .assistant, content: [.text(t)])
        case .toolCalls(let calls):
            message = Message(role: .assistant, content: [], toolCalls: calls.enumerated().map { i, c in
                c.id.isEmpty ? ToolCall(id: "call_\(n + 1)_\(i + 1)", name: c.name, arguments: c.arguments) : c
            })
        case .message(let m): message = m
        case .failure(let error): throw error
        case .respond(let answer): message = try await answer(request)
        }
        return Completion(message: message, stopReason: message.toolCalls.isEmpty ? .endTurn : .toolUse, usage: usage, model: id)
    }

    public nonisolated func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do {
                    let done = try await self.complete(request)
                    let text = done.message.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
                    for (i, word) in text.split(separator: " ", omittingEmptySubsequences: false).enumerated() where !text.isEmpty {
                        try Task.checkCancellation()
                        c.yield(.textDelta((i == 0 ? "" : " ") + word))
                    }
                    for call in done.message.toolCalls { c.yield(.toolCallDelta(id: call.id, name: call.name, argumentsFragment: call.arguments.dump())) }
                    c.yield(.usage(done.usage))
                    c.yield(.done(done))
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}
