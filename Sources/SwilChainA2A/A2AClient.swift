// A2A client (v1.0 JSON-RPC): call a remote agent, and wrap it as an Agent (A2ARemoteAgent) or as a Tool (A2ARemoteTool).
// SendMessage waits for the server; a task that comes back unfinished is polled with GetTask until it ends, asks the caller something
// or `timeout` passes.
import Foundation
import os
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents

/// Sends A2A JSON-RPC requests and polls unfinished tasks on behalf of one caller.
public final class A2AClient: Sendable {
    /// One HTTP exchange: url, method, headers, body, timeout → status and body. The default is `Http.request` off the cooperative pool.
    public typealias Transport = @Sendable (String, String, [String: String], Data?, Double) async throws -> (status: Int, data: Data)
    /// The URLSession transport used for discovery and task requests.
    public static let http: Transport = { url, method, headers, body, timeout in
        try await Http.request(url, method: method, headers: headers, body: body, timeout: timeout)
    }

    /// The JSON-RPC endpoint (the card's `supportedInterfaces[0].url`).
    public let url: String
    /// Task deadline and delay between polls, in seconds.
    public let timeout: Double, pollEvery: Double
    let headers: @Sendable () -> [String: String], transport: Transport
    /// The task of a context that asked the caller something, which the next message in the context answers, and how many messages have
    /// named it so far.
    private let asking = OSAllocatedUnfairLock(initialState: [String: (task: String, named: Int)]())
    static let maxAsking = 100, maxNamed = 3

    /// Creates a client for a JSON-RPC endpoint. Headers are resolved for each exchange.
    public init(url: String, headers: @escaping @Sendable () -> [String: String] = { [:] }, timeout: Double = 300, pollEvery: Double = 1,
                transport: @escaping Transport = A2AClient.http) {
        self.url = url
        self.headers = headers
        self.timeout = timeout
        self.pollEvery = pollEvery
        self.transport = transport
    }

    /// The Agent Card at `base`/.well-known/agent-card.json.
    public static func card(base: String, headers: [String: String] = [:], transport: Transport = A2AClient.http) async throws -> JSON {
        let (status, data) = try await transport(base + "/.well-known/agent-card.json", "GET", headers.merging(["A2A-Version": "1.0"]) { a, _ in a }, nil, 30)
        guard status == 200, let c = JSON.parse(String(decoding: data, as: UTF8.self)), !c["name"].s.isEmpty else {
            throw SwilError.transport("no A2A agent card at \(base) (HTTP \(status))")
        }
        return c
    }

    /// A client for the card's first JSON-RPC interface.
    public convenience init(card: JSON, headers: @escaping @Sendable () -> [String: String] = { [:] }, timeout: Double = 300,
                            transport: @escaping Transport = A2AClient.http) throws {
        let u = card["supportedInterfaces"].arr.first { $0["protocolBinding"].s == "JSONRPC" }?["url"].str ?? card["url"].str
        guard let url = u, !url.isEmpty else { throw SwilError.value("the agent card has no JSON-RPC interface") }
        self.init(url: url, headers: headers, timeout: timeout, transport: transport)
    }

    /// One method call: its result, or `.transport("A2A <code>: <message>")`.
    public func call(_ method: String, _ params: JSON) async throws -> JSON { try result(await exchange(method, params)) }

    private typealias Answer = (status: Int, reply: JSON?)

    /// The server's answer to one method call.
    private func exchange(_ method: String, _ params: JSON) async throws -> Answer {
        let body = Data((["jsonrpc": "2.0", "id": J(UUID().uuidString.lowercased()), "method": J(method), "params": params] as JSON).dump().utf8)
        let h = headers().merging(["Content-Type": "application/json", "A2A-Version": "1.0"]) { a, _ in a }
        let (status, data) = try await transport(url, "POST", h, body, min(timeout, 100))
        return (status, JSON.parse(String(decoding: data, as: UTF8.self)))
    }

    private func result(_ answer: Answer) throws -> JSON {
        guard let reply = answer.reply, answer.status == 200 || !reply["error"].isNull else { throw SwilError.transport("A2A HTTP \(answer.status) from \(url)") }
        if !reply["error"].isNull { throw SwilError.transport("A2A \(reply["error"]["code"].int): \(reply["error"]["message"].s)") }
        return reply["result"]
    }

    /// Whether the server turned a message away before it ran anything, as it does when the message names a task that is unknown there or
    /// has ended: with -32001 or -32004, and older servers with -32600 or -32602.
    private static func refused(_ answer: Answer) -> Bool {
        [-32001, -32004, -32600, -32602, 400, 404, 409, 410, 422].contains(answer.reply?["error"]["code"].optInt ?? answer.status)
    }

    /// Send a message and return the task once it has ended or asks the caller something, or as it is after `timeout`. The next message
    /// in the `contextId` of a task that asks goes to that task as the answer, or starts another one if the server no longer takes it.
    /// An agent that answers with a message instead of a task gives the same JSON: a completed task without an id, its status holding
    /// the message.
    public func send(_ text: String, data: JSON? = nil, contextId: String? = nil, wait: Bool = true) async throws -> JSON {
        let asked = contextId.flatMap { context in
            asking.withLock { tasks -> String? in
                guard let (task, named) = tasks[context] else { return nil }
                // An answer that got no reply can be sent again, but a server that fails on the task each time must not hold the context up.
                tasks[context] = named + 1 < Self.maxNamed ? (task, named + 1) : nil
                return task
            }
        }
        return try await send(text, data: data, contextId: contextId, taskId: asked, orNew: true, wait: wait)
    }

    /// The same for an answer to the task `taskId`. With `orNew` the message starts another task when the server turns it away from that one.
    func send(_ text: String, data: JSON? = nil, contextId: String?, taskId: String?, orNew: Bool = false, wait: Bool = true) async throws -> JSON {
        let parts: [JSON] = (text.isEmpty ? [] : [["text": J(text)]]) + (data.map { [["data": $0]] } ?? [])
        func submit(to taskId: String?) async throws -> Answer {
            var m: JSON = ["messageId": J(UUID().uuidString.lowercased()), "role": "ROLE_USER", "parts": .array(parts)]
            if let contextId { m["contextId"] = J(contextId) }
            if let taskId { m["taskId"] = J(taskId) }          // by the protocol, a message that names only the context starts another task
            return try await exchange("SendMessage", ["message": m, "configuration": ["returnImmediately": .bool(!wait)]])
        }
        var answer = try await submit(to: taskId)
        if orNew, taskId != nil, Self.refused(answer) { answer = try await submit(to: nil) }
        let result = try result(answer)
        if let contextId, let taskId { asking.withLock { if $0[contextId]?.task == taskId { $0[contextId] = nil } } }
        if case .object = result["message"] {
            return ["contextId": J(result["message"]["contextId"].str ?? contextId ?? ""),
                    "status": ["state": "TASK_STATE_COMPLETED", "message": result["message"]]]
        }
        var task = noted(result["task"], in: contextId)
        guard case .object = task, Self.finished(task) || !task["id"].s.isEmpty else { throw SwilError.transport("A2A: neither a task nor a message from \(url)") }
        let deadline = now() + timeout
        while wait, !Self.finished(task), now() < deadline {
            try await Task.sleep(nanoseconds: UInt64(max(pollEvery, 0) * 1e9))
            task = noted(try await get(task["id"].s), in: task["contextId"].str)
        }
        return task
    }

    /// Fetches one task with an optional cap on the number of messages returned.
    public func get(_ id: String, historyLength: Int? = nil) async throws -> JSON {
        noted(try await call("GetTask", historyLength.map { ["id": J(id), "historyLength": .int($0)] } ?? ["id": J(id)]))
    }
    /// Lists tasks visible to the authenticated caller.
    public func list(_ params: JSON = [:]) async throws -> JSON { try await call("ListTasks", params) }
    /// Requests cancellation and returns the server's task result.
    public func cancel(_ id: String) async throws -> JSON { noted(try await call("CancelTask", ["id": J(id)])) }

    /// Remembers whether the task asks the caller something, and returns it. One that names no context is in the one it was sent to.
    private func noted(_ task: JSON, in contextId: String? = nil) -> JSON {
        var task = task
        if case .object = task, task["contextId"].s.isEmpty, let contextId { task["contextId"] = J(contextId) }
        let context = task["contextId"].s, id = task["id"].s, asks = Self.state(task) == "input-required" && !context.isEmpty && !id.isEmpty
        asking.withLock { tasks in
            if asks {
                if tasks.count >= Self.maxAsking { tasks.removeAll() }
                tasks[context] = (id, 0)
            } else if tasks[context]?.task == id { tasks[context] = nil }
        }
        return task
    }

    /// "completed", "working", … from a v1.0 or v0.3 task.
    public static func state(_ task: JSON) -> String {
        task["status"]["state"].s.replacingOccurrences(of: "TASK_STATE_", with: "").lowercased().replacingOccurrences(of: "_", with: "-")
    }
    /// Whether polling can stop for this task state: the task has ended, or it asks the caller something (`input-required`). One that
    /// waits for an authorization (`auth-required`) goes on by itself once that is given elsewhere.
    public static func finished(_ task: JSON) -> Bool {
        let state = state(task)
        return A2AServer.terminal.contains(state) || state == "input-required"
    }
    /// The reply as text: the artifacts' parts, else the status message's; both for a task that asks something. A data part is given as
    /// JSON, and a file as one line that names it.
    public static func reply(_ task: JSON) -> String {
        let made = task["artifacts"].arr.flatMap { $0["parts"].arr }
        let parts = made + (task["artifacts"].arr.isEmpty || state(task) == "input-required" ? task["status"]["message"]["parts"].arr : [])
        return parts.compactMap { part in
            if let t = part["text"].str { return t }
            if !part["data"].isNull { return part["data"].readable(indent: 1) }
            let file = part["file"].isNull ? part : part["file"]                      // v0.3 nests what v1.0 says on the part
            let facts = ["filename", "name", "url", "uri", "mediaType", "mimeType"].compactMap { file[$0].str }
            guard !facts.isEmpty || !file["raw"].isNull || !file["bytes"].isNull else { return nil }
            return "[file" + (facts.isEmpty ? "" : ": " + facts.joined(separator: ", ")) + "]"
        }.joined(separator: "\n")
    }
}

/// Synchronous wrappers for plain threads (Blocking.wait).
extension A2AClient {
    /// Fetches an agent card from a plain thread.
    @available(*, noasync)
    public static func card(base: String, headers: [String: String] = [:], transport: @escaping Transport = A2AClient.http) throws -> JSON {
        try Blocking.wait { try await card(base: base, headers: headers, transport: transport) }
    }
    /// Performs one JSON-RPC exchange on a plain thread.
    @available(*, noasync)
    public func call(_ method: String, _ params: JSON) throws -> JSON { try Blocking.wait { try await self.call(method, params) } }
    /// Submits a message from a plain thread, optionally waiting for completion.
    @available(*, noasync)
    public func send(_ text: String, data: JSON? = nil, contextId: String? = nil, wait: Bool = true) throws -> JSON {
        try Blocking.wait { try await self.send(text, data: data, contextId: contextId, wait: wait) }
    }
    /// Reads a task from a plain thread.
    @available(*, noasync)
    public func get(_ id: String, historyLength: Int? = nil) throws -> JSON { try Blocking.wait { try await self.get(id, historyLength: historyLength) } }
    /// Lists the caller's tasks from a plain thread.
    @available(*, noasync)
    public func list(_ params: JSON = [:]) throws -> JSON { try Blocking.wait { try await self.list(params) } }
    /// Requests cancellation from a plain thread.
    @available(*, noasync)
    public func cancel(_ id: String) throws -> JSON { try Blocking.wait { try await self.cancel(id) } }
}

/// A remote A2A agent as a local Agent. Each thread keeps its own contextId; `fresh` starts a new one. When the remote agent asks
/// something back, `respond` throws the question, and the next message in that thread answers it.
public actor A2ARemoteAgent: Agent {
    public nonisolated let name: String
    let client: A2AClient
    private var contexts: [String: String] = [:]
    static let maxThreads = 100

    /// Wraps the client as a named agent with a context for each conversation thread.
    public init(name: String, client: A2AClient) {
        self.name = name
        self.client = client
    }

    public func respond(_ input: AgentInput) async throws -> AgentOutput {
        let ctx = (input.fresh ? nil : contexts[input.thread]) ?? UUID().uuidString.lowercased()
        if contexts[input.thread] == nil, contexts.count >= Self.maxThreads { contexts.removeAll() }
        contexts[input.thread] = ctx
        let task = try await client.send(input.text, data: input.data, contextId: ctx)
        let state = A2AClient.state(task), reply = A2AClient.reply(task)
        guard state == "completed" else { throw SwilError.runtime("\(name): \(state)\(reply.isEmpty ? "" : ": " + reply)") }
        return AgentOutput(text: reply, data: task, sessionId: task["contextId"].str ?? ctx, engine: "a2a")
    }
}

/// A remote A2A agent as a Tool: `message` in, the reply out. `context_id` continues a conversation, and `task_id` answers what a task asked.
public struct A2ARemoteTool: SyncTool {
    let client: A2AClient
    /// The local tool name, its model-facing description, and the character limit for a message.
    public let name: String, description: String, maxText: Int
    public var params: [ToolParam] {
        [ToolParam(name: "message", type: "string", maxLength: maxText)]
            + ["context_id", "task_id"].map { ToolParam(name: $0, type: "string", required: false, maxLength: 100) }
    }
    public var inputSchema: JSONSchema { .object(params) }
    public var hints: ToolHints { ToolHints(openWorld: true) }

    /// Exposes the client's SendMessage operation with a bounded message parameter.
    public init(client: A2AClient, name: String, description: String, maxText: Int = 20_000) {
        self.client = client
        self.name = name
        self.description = description
        self.maxText = maxText
    }

    /// Named and described by the agent's card. In the name, characters other than ASCII letters and digits become `_`, and it ends
    /// after 64 characters, because model providers refuse other tool names. A name that loses letters that way ends in a hash of the
    /// card's name, so that two such agents keep two names.
    public init(client: A2AClient, card: JSON, name: String? = nil) {
        let title = card["name"].s
        var tool = "a2a_" + String(title.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        if tool.count > 64 || title.contains(where: { !$0.isASCII && ($0.isLetter || $0.isNumber) }) { tool = tool.cut(55) + "_" + sha256Hex(title).cut(8) }
        self.init(client: client, name: name ?? tool, description: card["description"].str ?? title)
    }

    /// `OK: <name> context <id>` and the whole reply, or `FAIL: <name>: <state or error>`. An agent that asks something back gives
    /// `FAIL: <name>: input-required: <question>` and the `context_id` and `task_id` to answer with. A message that names no task never
    /// counts as the answer: a model can send several at once.
    public func call(_ args: JSON) async throws -> String {
        let a = try ToolDispatch.bounded(self, args)
        if let m = ToolDispatch.missing(self, a) { return ToolDispatch.fmt(false, "\(name): missing argument '\(m)'") }
        func id(_ name: String) -> String? { a[name].s.isEmpty ? nil : a[name].s }              // a model may fill in what it has no value for
        do {
            let task = try await client.send(a["message"].s, contextId: id("context_id"), taskId: id("task_id"))
            let state = A2AClient.state(task), reply = A2AClient.reply(task), context = task["contextId"].s
            if state == "completed" { return ToolDispatch.answer(name + (context.isEmpty ? "" : " context \(context)"), reply) }
            let ids = [("context_id", context), ("task_id", task["id"].s)].filter { !$0.1.isEmpty }.map { "\($0.0) \($0.1)" }.joined(separator: " and ")
            return "FAIL: \(name): \(state)" + (reply.isEmpty ? "" : ": " + reply)
                + (state == "input-required" && !ids.isEmpty ? "\nTo answer, send a message with \(ids)" : "")
        } catch { return ToolDispatch.fmt(false, "\(name): \(error)") }
    }

    /// The same from a plain thread (Blocking.wait).
    @available(*, noasync)
    public func call(_ args: JSON) throws -> String { try Blocking.wait { try await self.call(args) } }
}

@_spi(Internal) extension A2ARemoteTool: DelegatingTool {}
