// Client for an outside MCP server over stdio (one process per client, started on first use, requests serialised), and its
// tools as Tool values (MCPRemoteTool). The studio calls it StdioMCP; its Xcode, GitHub and VS Code bridges use it.
import Foundation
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
    private var proc: Process?, input: FileHandle?, inbox = Inbox(), nextId = 1
    // Child process I/O can block. Each exchange stays on this dedicated executor through its reply.
    private let executor = DispatchSerialQueue(label: "swilchain.mcp.client")
    /// Serial executor for blocking subprocess I/O.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    /// Installs a custom transport, or restores stdio when passed nil.
    public func setTransport(_ value: Transport?) { transport = value }
    @_spi(Internal) public func setCache(_ value: [String: String]) { cache = value }
    @_spi(Internal) public func remember(_ value: String, for key: String) { cache[key] = value }

    /// FileHandle delivers stdout on its own thread, even while the client is idle. Only the current request keeps a reply.
    private final class Inbox: @unchecked Sendable {  // unchecked: condition protects all fields, including partial lines
        private let condition = NSCondition()  // thread-bound: pipe callbacks wake the dedicated process executor
        private var buffer = Data(), waiting: Int?, reply: JSON?, closed = false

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
            buffer.append(data)
            while let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                if let message = JSON.parse(String(decoding: line, as: UTF8.self)), let id = message["id"].optInt, id == waiting {
                    reply = message
                }
                buffer.removeSubrange(...end)
            }
            condition.signal()
        }

        func take(label: String, method: String, timeout: Double) throws -> JSON {
            let deadline = Date().addingTimeInterval(timeout)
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

    /// `label` names the server in errors ("Xcode did not answer …"); `launch` gives the command that speaks MCP on stdio.
    public init(_ label: String, client: String, launch: @escaping Launch) {
        self.label = label
        self.clientName = client
        self.launch = launch
    }

    /// Forget cached tools and memo (tests; a stopped server restarts by itself).
    public func reset() {
        listedTools = nil
        cache.removeAll()
    }

    private func start() throws {
        if let p = proc, p.isRunning { return }
        try? input?.close(); input = nil   // release the dead server's stdin pipe before restarting
        let (exe, args, env) = try launch()
        let p = Process(), inPipe = Pipe(), outPipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let env = env { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
        p.standardInput = inPipe
        p.standardOutput = outPipe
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
        _ = try send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": J(clientName), "version": "1"]], timeout: 30)
        input?.write(Data(((["jsonrpc": "2.0", "method": "notifications/initialized"] as JSON).dump() + "\n").utf8))
    }

    private func send(_ method: String, _ params: JSON, timeout: Double) throws -> JSON {
        let id = nextId
        nextId += 1
        let msg: JSON = ["jsonrpc": "2.0", "id": .int(id), "method": J(method), "params": params]
        if let t = transport { return try t(msg) }
        inbox.expect(id)
        try input?.write(contentsOf: Data((msg.dump() + "\n").utf8))
        return try inbox.take(label: label, method: method, timeout: timeout)
    }

    /// Sends a JSON-RPC method and returns its result before the deadline.
    public func request(_ method: String, _ params: JSON = [:], timeout: Double = 120) throws -> JSON {
        if transport == nil { try start() }
        let r = try send(method, params, timeout: timeout)
        if let e = r["error"]["message"].str { throw SwilError.value("\(label): \(e)") }
        return r["result"]
    }

    /// Discovers the server's advertised tool definitions.
    public func tools() throws -> [JSON] {
        if let t = listedTools, transport != nil || proc?.isRunning == true { return t }
        let t = try request("tools/list")["tools"].arr
        listedTools = t
        return t
    }

    /// Call one tool; returns its text and whether the server marked it as an error.
    public func call(_ name: String, _ args: JSON, timeout: Double) throws -> (String, Bool) {
        let r = try request("tools/call", ["name": J(name), "arguments": args], timeout: timeout)
        let text = r["content"].arr.compactMap { $0["text"].str }.joined(separator: "\n")
        return (text.isEmpty ? r["structuredContent"].dump(indent: 1) : text, r["isError"].truthy)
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

    /// `OK: <name>` with the server's text, or `FAIL: <name>: <text>` when the server marked it as an error.
    public func call(_ args: JSON) async throws -> String {
        let (text, err) = try await client.call(remoteName, args, timeout: timeout)
        return ToolDispatch.fmt(!err, "\(remoteName)\(err ? ": " + text.cut(200) : "")", err ? nil : J(text))
    }
}

extension MCPRemoteTool {
    /// Synchronous tool dispatch from a plain thread.
    public func call(_ args: JSON) throws -> String { try Blocking.wait { try await self.call(args) } }
}
