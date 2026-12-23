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
    /// The task of a context that asked the caller something: the next message in the context answers it.
    private let asking = OSAllocatedUnfairLock(initialState: [String: String]())
    static let maxAsking = 100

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
    public func call(_ method: String, _ params: JSON) async throws -> JSON { try Self.result(await exchange(method, params)) }

    /// The server's reply to one method call: it holds a result or an error.
    private func exchange(_ method: String, _ params: JSON) async throws -> JSON {
        let body = Data((["jsonrpc": "2.0", "id": J(UUID().uuidString.lowercased()), "method": J(method), "params": params] as JSON).dump().utf8)
        let h = headers().merging(["Content-Type": "application/json", "A2A-Version": "1.0"]) { a, _ in a }
        let (status, data) = try await transport(url, "POST", h, body, min(timeout, 100))
        guard let reply = JSON.parse(String(decoding: data, as: UTF8.self)), status == 200 || !reply["error"].isNull else {
            throw SwilError.transport("A2A HTTP \(status) from \(url)")
        }
        return reply
    }

    private static func result(_ reply: JSON) throws -> JSON {
        if !reply["error"].isNull { throw SwilError.transport("A2A \(reply["error"]["code"].int): \(reply["error"]["message"].s)") }
        return reply["result"]
    }

    /// Send a message and return the task once it has ended or asks the caller something, or as it is after `timeout`. The next message
    /// in the `contextId` of a task that asks goes to that task as the answer. An agent that answers with a message instead of a task
    /// gives the same JSON: a completed task without an id, its status holding the message.
    public func send(_ text: String, data: JSON? = nil, contextId: String? = nil, wait: Bool = true) async throws -> JSON {
        var parts: [JSON] = []
        if !text.isEmpty { parts.append(["text": J(text)]) }
        if let d = data { parts.append(["data": d]) }
        var m: JSON = ["messageId": J(UUID().uuidString.lowercased()), "role": "ROLE_USER", "parts": .array(parts)]
        if let c = contextId {
            m["contextId"] = J(c)
            // By the protocol a message goes on with a task only when it names it: the context alone starts another task there.
            if let task = asking.withLock({ $0[c] }) { m["taskId"] = J(task) }
        }
        let reply = try await exchange("SendMessage", ["message": m, "configuration": ["returnImmediately": .bool(!wait)]])
        if let c = contextId { asking.withLock { $0[c] = nil } }           // answered or refused; a message that got no reply can be sent again
        let result = try Self.result(reply)
        if case .object = result["message"] {
            return ["contextId": J(result["message"]["contextId"].str ?? contextId ?? ""),
                    "status": ["state": "TASK_STATE_COMPLETED", "message": result["message"]]]
        }
        var task = noted(result["task"])
        guard case .object = task, Self.finished(task) || !task["id"].s.isEmpty else { throw SwilError.transport("A2A: neither a task nor a message from \(url)") }
        let deadline = now() + timeout
        while wait, !Self.finished(task), now() < deadline {
            try await Task.sleep(nanoseconds: UInt64(max(pollEvery, 0) * 1e9))
            task = try await get(task["id"].s)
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

    /// Remembers whether the task asks the caller something, and returns it.
    private func noted(_ task: JSON) -> JSON {
        let context = task["contextId"].s, id = task["id"].s
        asking.withLock { tasks in
            if Self.state(task) == "input-required", !context.isEmpty, !id.isEmpty {
                if tasks.count >= Self.maxAsking { tasks.removeAll() }
                tasks[context] = id
            } else if tasks[context] == id { tasks[context] = nil }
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

/// A remote A2A agent as a local Agent. Each thread keeps its own contextId; `fresh` starts a new one.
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

/// A remote A2A agent as a Tool: `message` (and `context_id` to continue a conversation) in, the reply out.
public struct A2ARemoteTool: SyncTool {
    let client: A2AClient
    /// The local tool name, its model-facing description, and the character limit for a message.
    public let name: String, description: String, maxText: Int
    public var params: [ToolParam] {
        [ToolParam(name: "message", type: "string", maxLength: maxText), ToolParam(name: "context_id", type: "string", required: false, maxLength: 100)]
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
    /// `FAIL: <name>: input-required: <question>` and the `context_id` to answer with.
    public func call(_ args: JSON) async throws -> String {
        let a = try ToolDispatch.bounded(self, args)
        if let m = ToolDispatch.missing(self, a) { return ToolDispatch.fmt(false, "\(name): missing argument '\(m)'") }
        do {
            let task = try await client.send(a["message"].s, contextId: a["context_id"].str)
            let state = A2AClient.state(task), reply = A2AClient.reply(task), context = task["contextId"].s
            if state == "completed" { return ToolDispatch.answer(name + (context.isEmpty ? "" : " context \(context)"), reply) }
            return "FAIL: \(name): \(state)" + (reply.isEmpty ? "" : ": " + reply)
                + (state == "input-required" && !context.isEmpty ? "\nTo answer, send a message with context_id \(context)" : "")
        } catch { return ToolDispatch.fmt(false, "\(name): \(error)") }
    }

    /// The same from a plain thread (Blocking.wait).
    @available(*, noasync)
    public func call(_ args: JSON) throws -> String { try Blocking.wait { try await self.call(args) } }
}

@_spi(Internal) extension A2ARemoteTool: DelegatingTool {}
