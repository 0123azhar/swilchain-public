// A generic MCP server: JSON-RPC 2.0 (initialize, ping, tools/list, tools/call) over any set of Tool values, served on stdio (one
// message per line) or HTTP (one message or a batch per POST). Tool errors come back as text with isError, never as RPC errors.
import Foundation
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainTools

/// Exposes tools over newline-delimited stdio or HTTP using MCP JSON-RPC.
public final class MCPToolServer: Sendable {
    /// Protocol version returned during initialization.
    public static let protocolVersion = "2025-06-18"

    /// What a call returns: the sentinel text, plus the path of a PNG to attach as an image (empty for none).
    public typealias Reply = (text: String, image: String)

    /// Server identity and usage instructions sent to connecting clients.
    public let name: String, version: String, instructions: String
    let tools: @Sendable () -> [any Tool]
    let hints: @Sendable (any Tool) -> ToolHints
    let call: @Sendable (String, JSON) -> Reply
    let onInitialize: (@Sendable (JSON) -> Void)?
    let onImage: (@Sendable (String) -> Void)?

    /// `tools` is read on every message. `call` runs a listed tool (unknown names are refused before it). `hints` gives each tool's
    /// annotations (default: the tool's own). `onInitialize` sees the initialize params; `onImage` sees each image path sent.
    public init(name: String, version: String = "1", instructions: String, tools: @escaping @Sendable () -> [any Tool],
                hints: @escaping @Sendable (any Tool) -> ToolHints = { $0.hints }, onInitialize: (@Sendable (JSON) -> Void)? = nil,
                onImage: (@Sendable (String) -> Void)? = nil, call: @escaping @Sendable (String, JSON) -> Reply) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
        self.hints = hints
        self.call = call
        self.onInitialize = onInitialize
        self.onImage = onImage
    }

    /// Serve a registry: each call goes through ToolRegistry's dispatch path, and a thrown error becomes `FAIL: <tool>: <error>`.
    public convenience init(name: String, version: String = "1", instructions: String, registry: ToolRegistry) {
        self.init(name: name, version: version, instructions: instructions, tools: { registry.tools }) { n, args in
            do { return (try registry.invoke(n, args), "") } catch { return (ToolDispatch.fmt(false, "\(n): \("\(error)".cut(300))", nil), "") }
        }
    }

    /// One tools/list entry per tool.
    public func listing() -> [JSON] {
        tools().map { ["name": J($0.name), "description": J($0.description), "inputSchema": $0.inputSchema.json, "annotations": hints($0).json] }
    }

    /// Tool result content: the text, plus the PNG at `image` (if any) as an image.
    @_spi(Internal) public static func content(_ text: String, _ image: String, onImage: ((String) -> Void)? = nil) -> [JSON] {
        var c: [JSON] = [["type": "text", "text": J(text)]]
        if !image.isEmpty, let png = FileManager.default.contents(atPath: image) {
            c.append(["type": "image", "mimeType": "image/png", "data": J(png.base64EncodedString())])
            onImage?(image)
        }
        return c
    }

    /// Answer one JSON-RPC message; nil for notifications.
    public func handle(_ msg: JSON) -> JSON? {
        let id = msg["id"]
        if id.isNull { return nil }                                // notification (initialized, cancelled): nothing to answer
        func result(_ r: JSON) -> JSON { ["jsonrpc": "2.0", "id": id, "result": r] }
        func error(_ code: Int, _ message: String) -> JSON { ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": J(message)]] }
        switch msg["method"].s {
        case "initialize":
            onInitialize?(msg["params"])
            return result(["protocolVersion": J(msg["params"]["protocolVersion"].str ?? Self.protocolVersion), "capabilities": ["tools": [:]],
                           "serverInfo": ["name": J(name), "version": J(version)], "instructions": J(instructions)])
        case "ping": return result([:])
        case "tools/list": return result(["tools": .array(listing())])
        case "tools/call":
            let name = msg["params"]["name"].s
            guard tools().contains(where: { $0.name == name }) else { return error(-32602, "unknown tool \(name)") }
            let r = call(name, msg["params"]["arguments"].isNull ? [:] : msg["params"]["arguments"])
            return result(["content": .array(Self.content(r.text, r.image, onImage: onImage)), "isError": .bool(r.text.hasPrefix("FAIL"))])
        default: return error(-32601, "method not found: \(msg["method"].s)")
        }
    }

    static let parseError: JSON = ["jsonrpc": "2.0", "id": nil, "error": ["code": -32700, "message": "parse error"]]

    /// Answer one line of the stdio transport; nil when there is nothing to send.
    public func handleLine(_ line: String) -> String? {
        if line.trimmed.isEmpty { return nil }
        return (JSON.parse(line).map(handle) ?? Self.parseError).map { $0.dump() }
    }

    /// Serve stdin until it closes or the client stops reading, one JSON-RPC message per line each way.
    public func serve() { serve(to: .standardOutput) { readLine(strippingNewline: true) } }

    func serve(to output: FileHandle, _ next: () -> String?) {
        while let line = next() {
            guard let r = handleLine(line) else { continue }
            do { try output.write(contentsOf: Data((r + "\n").utf8)) } catch { return }   // the client has gone
        }
    }

    /// Answer one HTTP POST body: a message or a batch. 400 for unparsable JSON, 202 when only notifications came.
    public func http(_ r: HTTPRequest) -> HTTPResponse {
        guard let msg = JSON.parse(String(decoding: r.body, as: UTF8.self)) else { return .json(Self.parseError, 400) }
        if case .array(let batch) = msg {
            let out = batch.compactMap { handle($0) }
            return out.isEmpty ? .accepted() : .json(.array(out))
        }
        guard let reply = handle(msg) else { return .accepted() }
        return .json(reply)
    }

    /// Serve MCP over HTTP at `path` on host:port (POST only). `authorize` may answer instead (for example 401).
    public func listen(host: String = "127.0.0.1", port: UInt16, path: String = "/mcp", queue: DispatchQueue,
                       authorize: (@Sendable (HTTPRequest) -> HTTPResponse?)? = nil) throws -> HTTPListener {
        try HTTPServer.listen(host: host, port: port, queue: queue) { [self] r in
            guard r.path == path else { return .json(["error": "not found"], 404) }
            guard r.method == "POST" else { return HTTPResponse(status: 405, headers: ["Allow": "POST"], body: Data()) }
            if let denied = authorize?(r) { return denied }
            return http(r)
        }
    }
}

// async main API
extension MCPToolServer {
    /// `handle` off the cooperative pool: a tools/call may block for minutes.
    public func handle(_ msg: JSON) async -> JSON? {
        (try? await Blocking.run { self.handle(msg) }) ?? nil
    }

    /// Serves standard input to EOF off the cooperative executor.
    public func serve() async { try! await Blocking.run { self.serve() } }
    /// Handles an HTTP POST containing a JSON-RPC message or batch.
    public func http(_ request: HTTPRequest) async -> HTTPResponse { try! await Blocking.run { self.http(request) } }

    /// Starts the HTTP endpoint and returns a listener that the caller can cancel.
    public func listen(host: String = "127.0.0.1", port: UInt16, path: String = "/mcp", queue: DispatchQueue,
                       authorize: (@Sendable (HTTPRequest) -> HTTPResponse?)? = nil) async throws -> HTTPListener {
        try await Blocking.run { try self.listen(host: host, port: port, path: path, queue: queue, authorize: authorize) }
    }
}
