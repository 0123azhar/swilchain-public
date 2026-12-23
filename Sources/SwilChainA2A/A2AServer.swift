// A2A (Agent2Agent protocol, v1.0 with v0.3 aliases) for any Agent:
//   GET  /.well-known/agent-card.json   the Agent Card (header or query A2A-Version: 0.3 gives the v0.3 card)
//   POST <card.path>                    JSON-RPC 2.0, for the client the host authenticated
// Methods: SendMessage, GetTask, ListTasks, CancelTask (v0.3: message/send, tasks/get, tasks/cancel). No streaming or push.
// A text message is one agent turn; its data parts come along as the input's `data`, and one with a file is refused. Turns run one
// at a time on one consumer task, at most `maxWaiting` unfinished. A data part
// {"tool": NAME, "args": {...}} runs one host tool at once (when the host gives `tool`). SendMessage waits up to `waitCap` seconds;
// a longer turn comes back WORKING and the caller polls GetTask. The agent keeps one conversation and its thread is the contextId:
// a turn continues it only when its client and contextId are the previous turn's, otherwise it starts fresh (AgentInput.fresh).
// Tasks belong to the client that sent them; the A2ATaskStore keeps them within its retention.
import Foundation
import os
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainAgents

/// What the card says about the agent. OAuth paths are relative to the issuer.
public struct A2ACard: Sendable {
    /// OAuth authorization-code discovery fields advertised by the agent.
    public struct OAuth: Sendable {
        /// Security scheme identifier and descriptions of its scopes.
        public var scheme: String, scopes: [String: String]
        /// Issuer-relative paths for authorization, token exchange and discovery.
        public var authorize = "/authorize", token = "/token", metadata = "/.well-known/oauth-authorization-server"
        /// Advertises a named security scheme with the supplied scopes.
        public init(scheme: String, scopes: [String: String]) {
            self.scheme = scheme
            self.scopes = scopes
        }
    }
    /// Identity, human-readable purpose and release version advertised to peers.
    public var name: String, description: String, version: String
    /// Skill descriptions included verbatim in the discovery document.
    public var skills: JSON
    /// Media types accepted and returned by this agent.
    public var defaultInputModes: [String], defaultOutputModes: [String]
    /// The JSON-RPC endpoint.
    public var path: String
    /// Optional authorization scheme advertised on the card.
    public var oauth: OAuth?

    /// Describes an agent and the path where peers can reach its JSON-RPC service.
    public init(name: String, description: String, version: String = "1", skills: JSON, defaultInputModes: [String] = ["text/plain"],
                defaultOutputModes: [String] = ["text/plain"], path: String = "/a2a", oauth: OAuth? = nil) {
        self.name = name
        self.description = description
        self.version = version
        self.skills = skills
        self.defaultInputModes = defaultInputModes
        self.defaultOutputModes = defaultOutputModes
        self.path = path
        self.oauth = oauth
    }

    /// The v1.0 card, or the v0.3 one.
    public func json(issuer: String, v03: Bool) -> JSON {
        let url = J(issuer + path)
        var c: JSON = ["name": J(name), "version": J(version), "skills": skills, "description": J(description),
                       "defaultInputModes": J(defaultInputModes), "defaultOutputModes": J(defaultOutputModes)]
        let scopeNames = J((oauth?.scopes.keys).map { Array($0).sorted() } ?? [])
        let flow: JSON? = oauth.map { o in
            ["authorizationUrl": J(issuer + o.authorize), "tokenUrl": J(issuer + o.token), "refreshUrl": J(issuer + o.token),
             "scopes": .object(o.scopes.mapValues { J($0) })]
        }
        if v03 {
            c["protocolVersion"] = "0.3.0"; c["url"] = url; c["preferredTransport"] = "JSONRPC"
            c["capabilities"] = ["streaming": false, "pushNotifications": false, "stateTransitionHistory": false]
            if let o = oauth, var f = flow {
                f["pkceRequired"] = nil                               // an explicit null, as the deployed v0.3 card has
                c["securitySchemes"] = .object([o.scheme: ["type": "oauth2", "flows": ["authorizationCode": f]]])
                c["security"] = [.object([o.scheme: scopeNames])]
            }
        } else {
            c["supportedInterfaces"] = [["url": url, "protocolBinding": "JSONRPC", "protocolVersion": "1.0"],
                                        ["url": url, "protocolBinding": "JSONRPC", "protocolVersion": "0.3"]]
            c["capabilities"] = ["streaming": false, "pushNotifications": false, "extendedAgentCard": false]
            if let o = oauth, var f = flow {
                f["pkceRequired"] = true
                c["securitySchemes"] = .object([o.scheme: ["oauth2SecurityScheme": ["flows": ["authorizationCode": f],
                                                                                    "oauth2MetadataUrl": J(issuer + o.metadata)]]])
                c["securityRequirements"] = [["schemes": .object([o.scheme: ["list": scopeNames]])]]
            }
        }
        return c
    }
}

/// Serves one agent over A2A, serializing its turns and tracking each client's tasks.
///
/// A task is `submitted` until its turn starts, then `working`, then `completed` or `failed`. A message that finds
/// `maxWaiting` unfinished tasks is `rejected`. `CancelTask` cancels only a `submitted` task, whose turn then never starts.
/// Only the client that sent a task can get, list, cancel or follow up on it; to any other client it does not exist.
///
/// The agent keeps one conversation. A turn continues it only when the same client sends it with the same contextId as
/// the previous turn; any other turn starts fresh (`AgentInput.fresh`). The agent's `thread` is the contextId, so an agent
/// that keeps a history per thread shares it with every client that names the same contextId.
///
/// Call `recover()` once when the server starts, before it serves.
public final class A2AServer: Sendable {
    /// Bounds on queued turns and message size.
    public struct Limits: Sendable {
        /// Maximum unfinished turns of all clients together, and maximum text length in characters.
        public var maxWaiting: Int, maxText: Int
        /// Sets the queue capacity and message size limit.
        public init(maxWaiting: Int = 5, maxText: Int = 20_000) {
            self.maxWaiting = maxWaiting
            self.maxText = maxText
        }
    }
    /// Texts the caller sees. `{n}` in `busy` is the waiting limit; `failed` is followed by the error.
    public struct Texts: Sendable {
        /// Reply for a full queue. The server substitutes the waiting limit for `{n}`.
        public var busy = "The agent already has {n} messages waiting; send this again when they finish."
        /// Reply when cancellation is requested after a turn starts.
        public var cannotStop = "a running agent turn cannot be stopped; poll GetTask"
        /// Prefix added to the error from a failed turn.
        public var failed = "The agent could not answer: "
        /// Failure message for unfinished tasks recovered after restart.
        public var restarted = "The server restarted before this finished; send the message again."
        /// Uses the default English messages for task failures.
        public init() {}
    }
    /// Handles a named tool and its JSON arguments from a message data part.
    public typealias ToolCall = @Sendable (String, JSON) -> String

    @_spi(Internal) public static let terminal: Set<String> = ["completed", "failed", "canceled", "rejected"]
    private static let reasons = [-32001: "TASK_NOT_FOUND", -32002: "TASK_NOT_CANCELABLE", -32003: "PUSH_NOTIFICATION_NOT_SUPPORTED",
                                 -32004: "UNSUPPORTED_OPERATION", -32005: "CONTENT_TYPE_NOT_SUPPORTED", -32007: "EXTENDED_AGENT_CARD_NOT_CONFIGURED",
                                 -32009: "VERSION_NOT_SUPPORTED"]

    /// Discovery information served at the well-known agent card path.
    public let card: A2ACard
    let agent: any Agent, store: any A2ATaskStore, limits: Limits, texts: Texts
    let tool: ToolCall?, auditor: (any Auditor)?, auditActor: String
    let waitCap: @Sendable () -> Double
    let turns: AsyncStream<String>.Continuation                   // one turn at a time: the agent keeps one conversation

    /// Runs one agent turn at a time. Unfinished sends return a task for polling after `waitCap` seconds.
    /// The optional tool handler serves data parts. `label` is accepted for source compatibility.
    public init(card: A2ACard, agent: any Agent, store: any A2ATaskStore = InMemoryTaskStore(), tool: ToolCall? = nil, limits: Limits = .init(),
                texts: Texts = .init(), auditor: (any Auditor)? = nil, auditActor: String = "a2a", waitCap: @escaping @Sendable () -> Double = { 90 },
                label: String = "swilchain-a2a") {
        self.card = card
        self.agent = agent
        self.store = store
        self.tool = tool
        self.limits = limits
        self.texts = texts
        self.auditor = auditor
        self.auditActor = auditActor
        self.waitCap = waitCap
        let (queued, turns) = AsyncStream<String>.makeStream()
        self.turns = turns
        let failed = texts.failed, maxText = limits.maxText
        Task { for await id in queued { await Self.turn(id, store: store, agent: agent, failed: failed, maxText: maxText) } }
    }

    deinit { turns.finish() }

    // ---------------------------------------------------------------- tasks

    func task(_ id: String, client: String) async -> JSON? { Self.owned(await store.load()["tasks"][id], client: client) }

    static func owned(_ t: JSON, client: String) -> JSON? {
        if t.isNull || t["client"].s != client { return nil }          // JSON takes a nil literal: keep this an Optional nil
        return t
    }

    /// The server (re)started: turns that were running in a previous process will never finish.
    /// Fails every unfinished task with `Texts.restarted`, including any this process has already queued, so call it
    /// before serving. A turn of the previous process that ends afterwards does not change the failed task.
    public func recover() async {
        let restarted = texts.restarted
        await store.mutate { s in
            for (id, t) in s["tasks"].obj where !Self.terminal.contains(t["state"].s) {
                s["tasks"][id]["state"] = "failed"
                s["tasks"][id]["reply"] = J(restarted)
                s["tasks"][id]["at"] = .double(now())
            }
        }
    }

    /// The same from a plain thread (Blocking.wait).
    @available(*, noasync)
    public func recover() { waitFor { await self.recover() } }

    func audit(_ event: String, _ data: JSON) async { try? await auditor?.record(event, actor: auditActor, scope: nil, run: nil, ref: nil, data) }

    // ---------------------------------------------------------------- HTTP

    /// "1.0", "0.3" or "" from the A2A-Version header or query.
    private static func version(_ r: HTTPRequest) -> String {
        let v = (r.headers["a2a-version"] ?? r.query["A2A-Version"] ?? "").trimmed
        return v.split(separator: ".").prefix(2).joined(separator: ".")
    }

    @_spi(Internal) public func cardResponse(_ r: HTTPRequest, issuer: String) -> HTTPResponse {
        .json(card.json(issuer: issuer, v03: Self.version(r) == "0.3"), 200, ["Cache-Control": "public, max-age=300"])
    }

    enum Routed { case done(HTTPResponse?), rpc(String) }

    func routed(_ r: HTTPRequest, issuer: String, authenticate: (HTTPRequest) -> String?, unauthorized: (HTTPRequest) -> HTTPResponse) -> Routed {
        switch (r.method, r.path) {
        case ("GET", "/.well-known/agent-card.json"), ("GET", "/.well-known/agent.json"): return .done(cardResponse(r, issuer: issuer))
        case ("POST", card.path):
            guard let c = authenticate(r) else { return .done(unauthorized(r)) }
            return .rpc(c)
        case ("GET", card.path): return .done(HTTPResponse(status: 405, headers: ["Allow": "POST"], body: Data()))
        default: return .done(nil)
        }
    }

    /// The card at /.well-known/agent-card.json (and agent.json), JSON-RPC at `card.path`; nil for any other path.
    /// `authenticate` names the client, or nil to answer with `unauthorized`.
    public func route(_ r: HTTPRequest, issuer: String, authenticate: (HTTPRequest) -> String?,
                      unauthorized: (HTTPRequest) -> HTTPResponse = { _ in .json(["error": "unauthorized"], 401) }) async -> HTTPResponse? {
        switch routed(r, issuer: issuer, authenticate: authenticate, unauthorized: unauthorized) {
        case .done(let res): return res
        case .rpc(let c): return await rpc(r, client: c)
        }
    }

    /// The same from a plain thread: a waiting SendMessage answers through `later`.
    @available(*, noasync)
    public func route(_ r: HTTPRequest, issuer: String, authenticate: (HTTPRequest) -> String?,
                      unauthorized: (HTTPRequest) -> HTTPResponse = { _ in .json(["error": "unauthorized"], 401) }) -> HTTPResponse? {
        switch routed(r, issuer: issuer, authenticate: authenticate, unauthorized: unauthorized) {
        case .done(let res): return res
        case .rpc(let c): return rpc(r, client: c)
        }
    }

    /// Serve the card and JSON-RPC on host:port (every client is "anonymous" unless `authenticate` says otherwise).
    public func listen(host: String = "127.0.0.1", port: UInt16, issuer: String? = nil, queue: DispatchQueue,
                       authenticate: @escaping @Sendable (HTTPRequest) -> String? = { _ in "anonymous" }) throws -> HTTPListener {
        // Port 0 takes a free port: the card names the port the listener got, which is known once it is listening.
        let base = OSAllocatedUnfairLock(initialState: issuer ?? "http://\(host):\(port)")
        let listener = try HTTPServer.listen(host: host, port: port, queue: queue, respond: { [self] r in
            await route(r, issuer: base.withLock { $0 }, authenticate: authenticate) ?? .json(["error": "not found"], 404)
        })
        if issuer == nil, port == 0, let actual = listener.port { base.withLock { $0 = "http://\(host):\(actual)" } }
        return listener
    }

    /// Starts the HTTP listener asynchronously and returns a handle for stopping it.
    public func listen(host: String = "127.0.0.1", port: UInt16, issuer: String? = nil, queue: DispatchQueue,
                       authenticate: @escaping @Sendable (HTTPRequest) -> String? = { _ in "anonymous" }) async throws -> HTTPListener {
        try await Blocking.run { try self.listen(host: host, port: port, issuer: issuer, queue: queue, authenticate: authenticate) }
    }

    // ---------------------------------------------------------------- JSON-RPC

    /// A JSON-RPC answer: ready now, or a SendMessage that waits for its turn.
    enum Reply: Sendable { case now(HTTPResponse), wait(@Sendable () async -> HTTPResponse) }

    func fail(_ id: JSON, _ code: Int, _ message: String, v1: Bool = true) -> Reply {
        var e: JSON = ["code": .int(code), "message": J(message)]
        if v1, let r = Self.reasons[code] { e["data"] = [["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": J(r), "domain": "a2a-protocol.org"]] }
        return .now(.json(["jsonrpc": "2.0", "id": id, "error": e]))
    }

    func ok(_ id: JSON, _ result: JSON) -> Reply { .now(.json(["jsonrpc": "2.0", "id": id, "result": result])) }

    /// One JSON-RPC request from an authenticated client. A waiting SendMessage answers when its turn ends or `waitCap` passes.
    /// `tool` replaces the server's tool handler for this request.
    public func rpc(_ r: HTTPRequest, client: String, tool: ToolCall? = nil) async -> HTTPResponse {
        switch await reply(r, client: client, tool: tool) {
        case .now(let res): return res
        case .wait(let answer): return await answer()
        }
    }

    /// The same from a plain thread: a waiting SendMessage answers through `later`.
    @available(*, noasync)
    public func rpc(_ r: HTTPRequest, client: String, tool: ToolCall? = nil) -> HTTPResponse {
        switch waitFor({ await self.reply(r, client: client, tool: tool) }) {
        case .now(let res): return res
        case .wait(let answer):
            var res = HTTPResponse(status: 200, headers: [:], body: Data())
            res.later = { done in Task { done(await answer()) } }
            return res
        }
    }

    func reply(_ r: HTTPRequest, client: String, tool: ToolCall?) async -> Reply {
        guard let msg = JSON.parse(String(decoding: r.body, as: UTF8.self)), case .object = msg else {
            return .now(.json(["jsonrpc": "2.0", "id": nil, "error": ["code": -32700, "message": "parse error: send one JSON-RPC request object"]], 400))
        }
        let id = msg["id"], m = msg["method"].s, p = msg["params"].isNull ? JSON.object([:]) : msg["params"]
        let v1 = !m.contains("/")                                // v0.3 method names are category/action
        let ver = Self.version(r)
        if !ver.isEmpty, !["0.3", "1.0"].contains(ver) { return fail(id, -32009, "A2A version \(ver) is not supported; use 1.0 or 0.3", v1: v1) }
        switch m {
        case "SendMessage", "message/send": return await send(id, p, client: client, tool: tool ?? self.tool, v1: v1)
        case "GetTask", "tasks/get":
            guard let t = await task(p["id"].s, client: client) else { return fail(id, -32001, "task not found", v1: v1) }
            return ok(id, Self.wire(t, v1: v1, history: Self.historyLength(p)))
        case "CancelTask", "tasks/cancel": return await cancel(id, p["id"].s, client: client, v1: v1)
        case "ListTasks": return await list(id, p, client: client)
        case "SendStreamingMessage", "SubscribeToTask", "message/stream", "tasks/resubscribe":
            return fail(id, -32004, "streaming is not supported; use SendMessage and poll GetTask", v1: v1)
        case _ where m.contains("PushNotificationConfig") || m.hasPrefix("tasks/pushNotificationConfig/"):
            return fail(id, -32003, "push notifications are not supported; poll GetTask", v1: v1)
        case "GetExtendedAgentCard": return fail(id, -32007, "there is no extended agent card")
        case "agent/getAuthenticatedExtendedCard": return fail(id, -32004, "there is no extended agent card", v1: false)
        default: return .now(.json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": J("unknown method \(m.cut(60))")]]))
        }
    }

    static func historyLength(_ p: JSON) -> Int? {
        let h = p["historyLength"].isNull ? p["configuration"]["historyLength"] : p["historyLength"]
        return h.isNull ? nil : min(max(h.int, 0), 100)
    }

    func send(_ id: JSON, _ p: JSON, client: String, tool: ToolCall?, v1: Bool) async -> Reply {
        let m = p["message"], parts = m["parts"].arr, maxText = limits.maxText, maxWaiting = limits.maxWaiting
        guard !m["messageId"].s.isEmpty, !parts.isEmpty else { return fail(id, -32602, "message.messageId and message.parts are required", v1: v1) }
        if !m["taskId"].s.isEmpty {
            guard let t = await task(m["taskId"].s, client: client) else { return fail(id, -32001, "task not found", v1: v1) }
            return fail(id, -32004, Self.terminal.contains(t["state"].s) ? "that task is finished; send a new message (same contextId continues the conversation)"
                        : "that task is still running; poll GetTask", v1: v1)
        }
        let text = parts.compactMap { $0["text"].str }.joined(separator: "\n").trimmed
        let given = parts.map { $0["data"] }.filter { !$0.isNull }
        let call = tool == nil ? nil : given.first { $0["tool"].str != nil }
        let data: JSON? = call ?? (given.count > 1 ? .array(given) : given.first)
        guard call != nil || !text.isEmpty else {
            return fail(id, -32005, tool == nil ? "send a text part" : "send a text part, or a data part {\"tool\": NAME, \"args\": {...}}", v1: v1)
        }
        guard parts.allSatisfy({ $0["text"].str != nil || !$0["data"].isNull }) else { return fail(id, -32005, "this agent reads only text and data parts", v1: v1) }
        guard text.count <= maxText, (data?.dump().count ?? 0) <= maxText else { return fail(id, -32602, "message is longer than \(maxText) characters", v1: v1) }
        let ctx = m["contextId"].s.isEmpty ? UUID().uuidString.lowercased() : m["contextId"].s.cut(100)
        let tid = UUID().uuidString.lowercased()
        var t: JSON = ["id": J(tid), "context": J(ctx), "client": J(client), "created": .double(now()), "at": .double(now()),
                       "user": ["id": J(m["messageId"].s.cut(100)), "text": J(text), "data": data ?? .null]]
        let hist = Self.historyLength(p)

        if let c = call, let run = tool {                         // host tool: quick, answered at once
            let name = c["tool"].s, args = c["args"].isNull ? [:] : c["args"]
            let out = await offPool { run(name, args) }
            t["state"] = J(out.hasPrefix("OK") ? "completed" : "failed")
            t["reply"] = J(out.cut(maxText))
            let done = t
            await store.mutate { $0["tasks"][tid] = done }
            await audit("a2a.tool", ["client": J(client), "tool": c["tool"], "task": J(tid)])
            return ok(id, v1 ? ["task": Self.wire(t, v1: true, history: hist)] : Self.wire(t, v1: false, history: hist))
        }
        let busyText = texts.busy.replacingOccurrences(of: "{n}", with: String(maxWaiting)), submitted = t
        let stored: JSON = await store.mutate { s in
            var t = submitted
            let busy = s["tasks"].obj.values.filter { !Self.terminal.contains($0["state"].s) }.count
            t["state"] = busy >= maxWaiting ? "rejected" : "submitted"
            if busy >= maxWaiting { t["reply"] = J(busyText) }
            s["tasks"][tid] = t
            return t
        }
        t = stored
        let queued = t["state"].s == "submitted"
        await audit("a2a.message", ["client": J(client), "task": J(tid), "queued": .bool(queued)])
        let fallback = t
        let answer: @Sendable () async -> HTTPResponse = { [self] in
            let cur = await task(tid, client: client) ?? fallback
            return .json(["jsonrpc": "2.0", "id": id, "result": v1 ? ["task": Self.wire(cur, v1: true, history: hist)] : Self.wire(cur, v1: false, history: hist)])
        }
        let immediate = v1 ? p["configuration"]["returnImmediately"].truthy : !p["configuration"]["blocking"].truthy
        if immediate || !queued {                                 // answered as stored, before the turn can start
            let reply = await answer()
            if queued { turns.yield(tid) }
            return .now(reply)
        }
        turns.yield(tid)
        let deadline = now() + waitCap(), store = store
        return .wait {
            while !Self.terminal.contains(await store.load()["tasks"][tid]["state"].s), now() < deadline {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
            }
            return await answer()
        }
    }

    /// Run one queued message as an agent turn (on the consumer task). A new contextId starts a fresh conversation.
    static func turn(_ id: String, store: any A2ATaskStore, agent: any Agent, failed: String, maxText: Int) async {
        let started: JSON? = await store.mutate { s in
            guard s["tasks"][id]["state"].s == "submitted" else { return nil }         // canceled while it waited
            s["tasks"][id]["state"] = "working"
            s["tasks"][id]["at"] = .double(now())
            var t = s["tasks"][id]
            // Continue only the same client's conversation in the same context. A store written before `client` was kept has none.
            let fresh = s["context"].s != t["context"].s || (s["client"].str ?? t["client"].s) != t["client"].s
            s["context"] = t["context"]
            s["client"] = t["client"]
            t["fresh"] = .bool(fresh)
            return t
        }
        guard let t = started else { return }
        var state = "completed", reply: String
        var input = AgentInput(text: t["user"]["text"].s, thread: t["context"].s, fresh: t["fresh"].truthy)
        if !t["user"]["data"].isNull { input.data = t["user"]["data"] }
        input.onlyThisTurn = true                                 // somebody else's turn in between does not end a client's conversation
        do { reply = try await agent.respond(input).passedOn }
        catch { state = "failed"; reply = failed + "\(error)" }
        let end = state, text = reply.cut(maxText)
        await store.mutate { s in
            guard s["tasks"][id]["state"].s == "working" else { return }
            s["tasks"][id]["state"] = J(end)
            s["tasks"][id]["reply"] = J(text)
            s["tasks"][id]["at"] = .double(now())
        }
    }

    func cancel(_ id: JSON, _ tid: String, client: String, v1: Bool) async -> Reply {
        guard let t = await task(tid, client: client) else { return fail(id, -32001, "task not found", v1: v1) }
        let notCancelable: @Sendable (String) -> String = { [texts] st in st == "working" ? texts.cannotStop : "task is already \(st)" }
        guard t["state"].s == "submitted" else { return fail(id, -32002, notCancelable(t["state"].s), v1: v1) }
        let out: JSON = await store.mutate { s in                  // the turn may have started since the check above
            guard s["tasks"][tid]["state"].s == "submitted" else { return ["refused": J(s["tasks"][tid]["state"].s)] }
            s["tasks"][tid]["state"] = "canceled"
            s["tasks"][tid]["at"] = .double(now())
            return ["task": s["tasks"][tid]]
        }
        if let st = out["refused"].str { return st.isEmpty ? fail(id, -32001, "task not found", v1: v1) : fail(id, -32002, notCancelable(st), v1: v1) }
        return ok(id, Self.wire(out["task"], v1: v1, history: nil))
    }

    func list(_ id: JSON, _ p: JSON, client: String) async -> Reply {
        let want = p["status"].s.replacingOccurrences(of: "TASK_STATE_", with: "").lowercased().replacingOccurrences(of: "_", with: "-")
        let time = p["statusTimestampAfter"], styles = [false, true].map { Date.ISO8601FormatStyle(includingFractionalSeconds: $0) }
        var after = 0.0
        if !time.isNull, time != "" {
            guard let date = styles.lazy.compactMap({ try? $0.parse(time.s) }).first else { return fail(id, -32602, "statusTimestampAfter is not an ISO 8601 time") }
            after = date.timeIntervalSince1970
        }
        let all = await store.load()["tasks"].obj.values.filter {
            $0["client"].s == client && (p["contextId"].s.isEmpty || $0["context"].s == p["contextId"].s)
                && (want.isEmpty || want == "unspecified" || $0["state"].s == want) && $0["at"].dbl > after
        }.sorted { $0["at"].dbl > $1["at"].dbl }
        let size = p["pageSize"].isNull ? 50 : min(max(p["pageSize"].int, 1), 100)
        let from = min(max(Int(p["pageToken"].s) ?? 0, 0), all.count)
        let page = all[from..<min(from + size, all.count)]
        let next = from + size < all.count ? String(from + size) : ""
        return ok(id, ["tasks": .array(page.map { Self.wire($0, v1: true, history: Self.historyLength(p), artifacts: p["includeArtifacts"].truthy) }),
                       "nextPageToken": J(next), "pageSize": .int(size), "totalSize": .int(all.count)])
    }

    // ---------------------------------------------------------------- wire format

    static func part(_ text: String, _ v1: Bool) -> JSON { v1 ? ["text": J(text)] : ["kind": "text", "text": J(text)] }

    static func message(_ id: String, _ t: JSON, agent: Bool, _ parts: [JSON], _ v1: Bool) -> JSON {
        var m: JSON = ["messageId": J(id), "contextId": t["context"], "taskId": t["id"], "parts": .array(parts),
                       "role": J(v1 ? (agent ? "ROLE_AGENT" : "ROLE_USER") : (agent ? "agent" : "user"))]
        if !v1 { m["kind"] = "message" }
        return m
    }

    /// A stored task as an A2A Task: v1.0 enums (TASK_STATE_*, ROLE_*) and oneof parts, or v0.3 lowercase states and `kind`.
    private static func wire(_ t: JSON, v1: Bool, history: Int?, artifacts: Bool = true) -> JSON {
        let st = t["state"].s
        let text = t["user"]["text"].s, data = t["user"]["data"]
        let sent = (text.isEmpty && !data.isNull ? [] : [part(text, v1)]) + (data.isNull ? [] : [v1 ? ["data": data] : ["kind": "data", "data": data]])
        let user = message(t["user"]["id"].s, t, agent: false, sent, v1)
        var msgs = [user]
        var status: JSON = ["state": J(v1 ? "TASK_STATE_" + st.uppercased().replacingOccurrences(of: "-", with: "_") : st),
                            "timestamp": J(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: t["at"].dbl)))]
        var out: JSON = ["id": t["id"], "contextId": t["context"]]
        if let reply = t["reply"].str {
            let agent = message(t["id"].s + "-reply", t, agent: true, [part(reply, v1)], v1)
            msgs.append(agent)
            if st == "completed" {
                if artifacts { out["artifacts"] = [["artifactId": J(t["id"].s + "-result"), "name": "reply", "parts": [part(reply, v1)]]] }
            } else { status["message"] = agent }
        }
        out["status"] = status
        let n = history ?? msgs.count
        if n > 0 { out["history"] = .array(Array(msgs.suffix(n))) }
        if !v1 { out["kind"] = "task" }
        return out
    }
}
