// Client for an outside MCP server over stdio (one process per client, started on first use, requests serialised) or over
// Streamable HTTP (StreamableHTTP below), and its tools as Tool values (MCPRemoteTool). The studio calls it StdioMCP; its
// Xcode, GitHub and VS Code bridges use it.
import Foundation
import os
@_spi(Internal) import SwilChainCore


/// Manages a stdio MCP subprocess and serializes tool discovery and calls.
public actor MCPClient {
    /// Supplies the executable, arguments and optional environment when connecting.
    public typealias Launch = @Sendable () throws -> (exe: String, args: [String], env: [String: String]?)
    /// Name used in diagnostics for this server.
    public nonisolated let label: String
    /// Sent as clientInfo.name in initialize.
    public nonisolated let clientName: String
    let launch: Launch
    /// An injectable JSON-RPC exchange for custom transports or tests.
    public typealias Transport = @Sendable (JSON) throws -> JSON
    @_spi(Internal) public private(set) var transport: Transport?, cache: [String: String] = [:]
    private var listedTools: [JSON]?
    private var nextId = 1
    #if os(macOS)
    private var proc: Process?, input: FileHandle?, inbox = Inbox()
    private var serverRuns: Bool { proc?.isRunning == true }
    #else
    private let serverRuns = false                                  // iOS lets no app start a server program
    #endif
    private let http: StreamableHTTP?
    private var httpReady = false
    /// Sessions (HTTP) or server processes (stdio) initialized so far.
    private var sessions = 0
    #if os(macOS)
    /// Tests: runs with the stdio server's process after a tools/list cursor's session was checked, before the cursor is sent.
    var beforeCursorPage: (@Sendable (Process?) -> Void)?
    func setBeforeCursorPage(_ hook: (@Sendable (Process?) -> Void)?) { beforeCursorPage = hook }
    #endif
    // Child process I/O can block. Each exchange stays on this dedicated executor through its reply.
    private let executor = DispatchSerialQueue(label: "swilchain.mcp.client")
    /// Serial executor for blocking subprocess I/O.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    /// Installs a custom transport, or restores stdio when passed nil.
    public func setTransport(_ value: Transport?) { transport = value }
    @_spi(Internal) public func setCache(_ value: [String: String]) { cache = value }
    @_spi(Internal) public func remember(_ value: String, for key: String) { cache[key] = value }

    #if os(macOS)
    /// FileHandle delivers stdout on its own thread, even while the client is idle. Only the current request keeps a reply.
    private final class Inbox: @unchecked Sendable {  // unchecked: condition protects all fields, including partial lines
        private let condition = NSCondition()  // thread-bound: pipe callbacks wake the dedicated process executor
        private var lines = LineCutter(), waiting: Int?, reply: JSON?, closed = false
        var hasClosed: Bool { condition.withLock { closed } }

        func expect(_ id: Int) {
            condition.lock()
            defer { condition.unlock() }
            waiting = id
            reply = nil
        }

        func receive(_ data: Data) {
            condition.lock()
            defer { condition.unlock() }
            closed = data.isEmpty
            for line in lines.add(data) {
                if let message = JSON.parse(line), let id = message["id"].optInt, id == waiting,
                   message["method"].isNull {                    // a request of the server's own may reuse the number
                    reply = message
                }
            }
            condition.signal()
        }

        func take(label: String, method: String, timeout: Double, by deadline: Date) throws -> JSON {
            condition.lock()
            defer { waiting = nil; reply = nil; condition.unlock() }
            while reply == nil {
                if closed { throw SwilError.value("\(label)'s MCP server stopped") }
                if !condition.wait(until: deadline), reply == nil {
                    throw SwilError.value("\(label) did not answer \(method) within \(Int(timeout))s")
                }
            }
            return reply!
        }
    }
    #endif

    /// `label` names the server in errors ("Xcode did not answer …"); `launch` gives the command that speaks MCP on stdio.
    /// iOS lets no app start a program: there, use the initializer with a `url`, or answer the requests yourself with ``setTransport(_:)``.
    public init(_ label: String, client: String, launch: @escaping Launch) {
        self.label = label
        self.clientName = client
        self.launch = launch
        self.http = nil
    }

    /// A client for the server at `url`, over MCP's Streamable HTTP transport. `headers` (for example `Authorization`) are
    /// resolved for each request. The session starts on first use and starts again when the server forgets it.
    public init(_ label: String, client: String, url: URL, headers: @escaping @Sendable () -> [String: String] = { [:] }) {
        self.label = label
        self.clientName = client
        self.launch = { throw SwilError.value("\(label) is an HTTP MCP server") }
        self.http = StreamableHTTP(url: url, headers: headers)
    }

    /// Ends the stdio server that this client started, and forgets what it listed. A later request starts another. A client that is released does
    /// the same, but tools from `remoteTools` hold their client.
    public func close() {
        stop()
        reset()
    }

    #if os(macOS)
    deinit {
        if let p = proc { Sh.end(p) }
        try? input?.close()
    }
    #endif

    /// Forget cached tools and memo. The server goes on; `close` ends it.
    public func reset() {
        listedTools = nil
        cache.removeAll()
    }

    private func start() throws {
        if let h = http {
            guard !httpReady else { return }
            reset()
            h.forgetSession()                                       // a new initialize never carries an old session's id
            _ = try result(send("initialize", Self.initialize(clientName), timeout: 30))
            _ = try h.post(Self.initialized, timeout: 30)
            httpReady = true
            sessions += 1
            return
        }
        #if os(macOS)
        if let p = proc, p.isRunning { return }
        stop()                             // release the dead server's stdin pipe before restarting
        let (exe, args, env) = try launch()
        let p = Process(), inPipe = Pipe(), outPipe = Pipe()
        Sh.command(p, exe, args, env: env.map { ProcessInfo.processInfo.environment.merging($0) { $1 } })
        p.standardInput = inPipe
        p.standardOutput = outPipe
        // A write to a server that has exited fails with EPIPE instead of raising SIGPIPE, which would end this process. One to a server
        // that does not read returns, so that `write` can give up at the request's timeout.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETFL, O_NONBLOCK)
        p.standardError = FileHandle.nullDevice
        let reader = Inbox()
        outPipe.fileHandleForReading.readabilityHandler = { fh in
            let data = fh.availableData
            reader.receive(data)
            if data.isEmpty { fh.readabilityHandler = nil; try? fh.close() }
        }
        do { try p.run() } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        inbox = reader
        proc = p
        input = inPipe.fileHandleForWriting
        reset()
        do {
            _ = try result(send("initialize", Self.initialize(clientName), timeout: 30))
            try write(Self.initialized, "notifications/initialized", timeout: 30, by: Date().addingTimeInterval(30))
        } catch {
            stop()                                                  // it did not initialize: it is not to be used
            throw error
        }
        sessions += 1
        #else
        throw SwilError.value("\(label) cannot start: iOS lets no app start a server program; give the server's url instead")
        #endif
    }

    /// Ends the stdio server, so that the next request starts a new one.
    private func stop() {
        #if os(macOS)
        if let p = proc { Sh.end(p) }
        try? input?.close()
        input = nil
        proc = nil
        #endif
    }

    static func initialize(_ client: String) -> JSON {
        ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": J(client), "version": "1"]]
    }
    static let initialized: JSON = ["jsonrpc": "2.0", "method": "notifications/initialized"]

    private func send(_ method: String, _ params: JSON, timeout: Double) throws -> JSON {
        let id = nextId
        nextId += 1
        let msg: JSON = ["jsonrpc": "2.0", "id": .int(id), "method": J(method), "params": params]
        if let t = transport { return try t(msg) }
        if let h = http {
            do { return try h.post(msg, timeout: timeout) ?? [:] } catch is StreamableHTTP.Timeout {
                throw SwilError.value("\(label) did not answer \(method) within \(Int(timeout))s")
            }
        }
        #if os(macOS)
        let deadline = Date().addingTimeInterval(timeout)
        inbox.expect(id)
        try write(msg, method, timeout: timeout, by: deadline)
        do { return try inbox.take(label: label, method: method, timeout: timeout, by: deadline) } catch {
            if inbox.hasClosed { stop() }                           // it answers no more, even if it runs on
            throw error
        }
        #else
        throw SwilError.value("\(label) has no server to answer \(method)")
        #endif
    }

    #if os(macOS)
    /// One line to the stdio server. A server that reads no more has stopped, even if it runs on. So has one that did not read the whole
    /// line before the deadline: it has a part of it, and would take the next request for the rest.
    private func write(_ msg: JSON, _ method: String, timeout: Double, by deadline: Date) throws {
        guard let input else { return }
        let line = Data((msg.dump() + "\n").utf8), pipe = input.fileDescriptor
        var sent = 0
        while sent < line.count {
            let n = line.withUnsafeBytes { Darwin.write(pipe, $0.baseAddress! + sent, $0.count - sent) }, why = errno
            if n >= 0 { sent += n; continue }
            if why == EINTR { continue }
            let left = deadline.timeIntervalSinceNow
            if why == EAGAIN, left > 0 {
                var room = pollfd(fd: pipe, events: Int16(POLLOUT), revents: 0)
                _ = poll(&room, 1, Int32(min(left, 3600) * 1000) + 1)
                continue
            }
            stop()
            throw SwilError.value(why == EAGAIN ? "\(label) did not answer \(method) within \(Int(timeout))s" : "\(label)'s MCP server stopped")
        }
    }
    #endif

    /// Sends a JSON-RPC method and returns its result before the deadline.
    public func request(_ method: String, _ params: JSON = [:], timeout: Double = 120) throws -> JSON {
        if transport == nil { try start() }
        let r: JSON
        do { r = try send(method, params, timeout: timeout) } catch is StreamableHTTP.SessionExpired {
            httpReady = false                                       // the server forgot the session: start a new one, once
            try start()
            r = try send(method, params, timeout: timeout)
        }
        return try result(r)
    }

    /// The result of a JSON-RPC reply, or its error as `<label>: <message>`.
    private func result(_ reply: JSON) throws -> JSON {
        let e = reply["error"]
        if !e.isNull { throw SwilError.value("\(label): \(e["message"].str ?? e.description)") }
        return reply["result"]
    }

    /// Discovers the server's advertised tool definitions, following `nextCursor` through every page. Only a complete listing
    /// is cached. A cursor the server already sent, or a page without a `tools` list, fails the listing. A listing that a new
    /// session or server process interrupts starts over from the first page, once.
    public func tools() throws -> [JSON] {
        if let t = listedTools, transport != nil || httpReady || serverRuns { return t }
        var all: [JSON] = [], seen: Set<String> = [], cursor: String?, session = sessions, restarted = false
        func startOver() throws {                                   // a cursor belongs to its session: list again from page one
            if restarted { throw SwilError.value("\(label) started a new session again while listing tools") }
            restarted = true
            all = []
            seen = []
            cursor = nil
        }
        while true {
            let page: JSON
            if let c = cursor {
                // The cursor is checked against, and sent to, one prepared session. Nothing in between starts another, so a
                // replacement never receives it: a stopped or expired session makes the listing start over from page one.
                if transport == nil { try start() }
                if sessions != session {
                    try startOver()
                    continue
                }
                #if os(macOS)
                beforeCursorPage?(proc)
                #endif
                do { page = try result(send("tools/list", ["cursor": J(c)], timeout: 120)) } catch is StreamableHTTP.SessionExpired {
                    httpReady = false
                    try startOver()
                    continue
                } catch where transport == nil && http == nil && !serverRuns {
                    try startOver()                                 // the stdio server stopped before it answered
                    continue
                }
            } else {
                page = try request("tools/list")                    // page one may go to a new session or server
                session = sessions
            }
            guard case .array(let tools) = page["tools"] else { throw SwilError.value("\(label) answered tools/list without a tools list") }
            all += tools
            cursor = page["nextCursor"].str.flatMap { $0.isEmpty ? nil : $0 }
            guard let c = cursor else { break }
            if !seen.insert(c).inserted { throw SwilError.value("\(label) repeated tools/list cursor \(c.cut(80))") }
        }
        listedTools = all
        return all
    }

    /// Call one tool; returns its answer as text and whether the server marked it as an error. The text covers every part of the
    /// answer: text as it is, an embedded text file under its address, and anything else (an image, audio, a binary file, a link) as
    /// one line that names it. An answer without text gives its `structuredContent` as JSON.
    public func call(_ name: String, _ args: JSON, timeout: Double) throws -> (String, Bool) {
        let r = try request("tools/call", ["name": J(name), "arguments": args], timeout: timeout)
        let parts = r["content"].arr, data = r["structuredContent"]
        let told = parts.contains { !$0["text"].s.isEmpty || !$0["resource"]["text"].s.isEmpty }   // servers repeat the data as text
        let lines = parts.map(Self.text) + (told || data.isNull ? [] : [data.readable(indent: 1)])
        return (lines.filter { !$0.isEmpty }.joined(separator: "\n"), r["isError"].truthy)
    }

    /// One part of a tool's answer as text.
    static func text(_ part: JSON) -> String {
        if let text = part["text"].str { return text }
        let file = part["resource"].isNull ? part : part["resource"], uri = file["uri"].str
        if let text = file["text"].str { return (uri.map { "[\($0)]\n" } ?? "") + text }
        let withheld = file["data"].isNull && file["blob"].isNull ? nil : "not shown"
        return "[" + ([part["type"].str, file["name"].str, uri, file["mimeType"].str, withheld].compactMap { $0 }).joined(separator: ", ") + "]"
    }
}

extension MCPClient {
    /// The server's tools as Tool values, named `prefix + name`; each call goes to this client.
    public func remoteTools(prefix: String = "", timeout: Double = 120) throws -> [MCPRemoteTool] {
        try tools().map { MCPRemoteTool(client: self, remote: $0, prefix: prefix, timeout: timeout) }
    }
}

/// One tool of an outside MCP server. Its schema passes through as is; bounds and required arguments still apply at dispatch.
public struct MCPRemoteTool: SyncTool {
    let client: MCPClient
    let remoteName: String
    public let name: String, description: String, inputSchema: JSONSchema, hints: ToolHints
    let timeout: Double
    public var params: [ToolParam] { [] }

    /// Wraps one discovered tool definition with a local name prefix and call timeout.
    public init(client: MCPClient, remote t: JSON, prefix: String = "", timeout: Double = 120) {
        self.client = client
        remoteName = t["name"].s
        name = prefix + remoteName
        description = t["description"].str ?? remoteName
        inputSchema = JSONSchema(raw: t["inputSchema"].isNull ? ["type": "object", "properties": [:]] : t["inputSchema"])
        let a = t["annotations"]
        hints = ToolHints(readOnly: a["readOnlyHint"].truthy, destructive: a["destructiveHint"].truthy, openWorld: a["openWorldHint"].truthy)
        self.timeout = timeout
    }

    /// `OK: <name>` with the server's whole answer, or `FAIL: <name>: <answer>` when the server marked it as an error.
    public func call(_ args: JSON) async throws -> String {
        let (text, err) = try await client.call(remoteName, args, timeout: timeout)
        return err ? "FAIL: \(remoteName)" + (text.isEmpty ? "" : ": " + text) : ToolDispatch.answer(remoteName, text)
    }
}

extension MCPRemoteTool {
    /// Synchronous tool dispatch from a plain thread.
    public func call(_ args: JSON) throws -> String { try Blocking.wait { try await self.call(args) } }
}

/// MCP's Streamable HTTP transport, client side: each message is a POST answered with JSON, or with an SSE stream that carries
/// the reply. The session id the server assigns is sent back on every later request. An exchange blocks its thread, the
/// client's own executor, as a stdio exchange does. It ends at the reply, even when the server keeps the stream open, and fails
/// with Timeout when no reply arrives within the request's timeout, however many other events the stream carries.
final class StreamableHTTP: Sendable {
    /// HTTP 404 to a request that carried a session id: the server forgot the session.
    struct SessionExpired: Error {}
    /// No reply within the request's timeout.
    struct Timeout: Error {}

    let url: URL
    let headers: @Sendable () -> [String: String]
    private let session = URLSession(configuration: .ephemeral)
    private let sessionId = OSAllocatedUnfairLock<String?>(initialState: nil)

    init(url: URL, headers: @escaping @Sendable () -> [String: String]) {
        self.url = url
        self.headers = headers
    }

    /// Stops sending the current session id, before a new initialize.
    func forgetSession() { sessionId.withLock { $0 = nil } }

    /// The reply that carries `msg`'s id, or nil for a notification.
    func post(_ msg: JSON, timeout: Double) throws -> JSON? {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.httpBody = Data(msg.dump().utf8)
        for (k, v) in headers() { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue(MCPToolServer.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        let sent = sessionId.withLock { $0 }
        if let s = sent { req.setValue(s, forHTTPHeaderField: "Mcp-Session-Id") }
        let (data, response) = try exchange(req, id: msg["id"], timeout: timeout)
        if response.statusCode == 404, sent != nil {
            sessionId.withLock { $0 = nil }
            throw SessionExpired()
        }
        if let s = response.value(forHTTPHeaderField: "Mcp-Session-Id"), !s.isEmpty { sessionId.withLock { $0 = s } }
        guard (200..<300).contains(response.statusCode) else { throw SwilError.transport("MCP HTTP \(response.statusCode) from \(url)") }
        let id = msg["id"]
        if id.isNull { return nil }
        guard let reply = Self.reply(to: id, in: data, sse: Self.isSSE(response)) else {
            throw SwilError.transport("MCP HTTP \(response.statusCode) from \(url) without a reply")
        }
        return reply
    }

    static func isSSE(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/event-stream") == true
    }

    /// The reply to `id` in a body: a message with that id and no method (a request of the server's own may reuse the number).
    /// While the body is still arriving (`complete` false), only the SSE events it has finished count.
    static func reply(to id: JSON, in data: Data, sse: Bool, complete: Bool = true) -> JSON? {
        let body = String(decoding: data, as: UTF8.self)
        return (sse ? events(body, complete: complete) : [body]).lazy.compactMap(JSON.parse)
            .first { $0["id"] == id && $0["method"].isNull }
    }

    /// The data of each event in an SSE body: its `data:` lines, joined by newlines. Without `complete`, the line still arriving
    /// and an event that no blank line has ended yet are left out.
    static func events(_ body: String, complete: Bool = true) -> [String] {
        var out: [String] = [], data: [String] = []
        // "\r\n" is one Character, so lines are split after normalising the three line endings SSE allows.
        var lines = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        if !complete { lines.removeLast() }
        for line in lines {
            if line.isEmpty {
                if !data.isEmpty { out.append(data.joined(separator: "\n")) }
                data = []
            } else if line.hasPrefix("data:") {
                let value = line.dropFirst(5)
                data.append(String(value.first == " " ? value.dropFirst() : value))
            }
        }
        if complete, !data.isEmpty { out.append(data.joined(separator: "\n")) }
        return out
    }

    /// Sends `req` and waits at most `timeout` seconds for its response: the whole body, or the SSE events up to the reply to `id`
    /// (the response head alone for a notification).
    private func exchange(_ req: URLRequest, id: JSON, timeout: Double) throws -> (Data, HTTPURLResponse) {
        let reader = Reader(id: id), task = session.dataTask(with: req)
        task.delegate = reader
        task.resume()
        if reader.done.wait(timeout: .now() + timeout) == .timedOut {
            task.cancel()
            throw Timeout()
        }
        let (data, response, error) = reader.state.withLock { ($0.data, $0.response, $0.error) }
        if let error { throw (error as? URLError)?.code == .timedOut ? Timeout() : error }
        guard let response else { throw SwilError.transport("no HTTP response from \(req.url?.absoluteString ?? "")") }
        return (data, response)
    }

    /// Collects one response as it arrives and signals `done` once, at the reply, the end of the body or an error.
    private final class Reader: NSObject, URLSessionDataDelegate, Sendable {
        struct State: Sendable { var data = Data(), response: HTTPURLResponse?, error: (any Error)?, finished = false }
        let id: JSON
        let state = OSAllocatedUnfairLock(initialState: State())
        let done = DispatchSemaphore(value: 0)  // thread-bound: holds the client's own executor until the reply, as a stdio exchange does

        init(id: JSON) { self.id = id }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            state.withLock { $0.response = response as? HTTPURLResponse }
            completionHandler(.allow)
            if id.isNull { finish(dataTask) }                     // a notification needs only the status
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let found = state.withLock { s in
                s.data.append(data)
                guard let r = s.response, StreamableHTTP.isSSE(r) else { return false }
                return StreamableHTTP.reply(to: id, in: s.data, sse: true, complete: false) != nil
            }
            if found { finish(dataTask) }                         // the server may keep the stream open after the reply
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            state.withLock { if !$0.finished { $0.error = error } }
            finish(nil)
        }

        private func finish(_ task: URLSessionTask?) {
            guard state.withLock({ s in defer { s.finished = true }; return !s.finished }) else { return }
            task?.cancel()
            done.signal()
        }
    }
}
