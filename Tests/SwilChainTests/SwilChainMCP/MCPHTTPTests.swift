// MCPClient over Streamable HTTP (JSON and SSE replies, session ids, an expired session, paged tool lists, streams left open)
// and the MCPServer component.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainTools
import XCTest

final class MCPHTTPTests: XCTestCase {
    static func tool(_ name: String) -> FunctionTool { FunctionTool(name: name, desc: name, params: [.s("name", required: false)]) { a in "OK: \(name) \(a["name"].s)" } }

    func testClientCallsTheToolsOfAnHTTPServer() async throws {
        let server = MCPToolServer(name: "greeter", instructions: "", registry: ToolRegistry([Self.tool("greet")]))
        let listener = try await server.listen(port: 0, queue: DispatchQueue(label: "mcp.http.test"))
        defer { listener.cancel() }
        let client = MCPClient("greeter", client: "test", url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(listener.port ?? 0)/mcp")))
        let tools = try await client.remoteTools()
        XCTAssertEqual(tools.map(\.name), ["greet"])
        let out = try await tools[0].call(["name": "Ada"])
        XCTAssertEqual(out, "OK: greet\nOK: greet Ada")
    }

    func testClientReadsSSERepliesAndRestartsAnExpiredSession() async throws {
        let log = Locked<[String]>([])
        let listener = try await HTTPServer.listen(port: 0, queue: DispatchQueue(label: "mcp.sse.test"), respond: { r in
            let msg = JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? [:], method = msg["method"].s
            guard r.headers["authorization"] == "Bearer t", r.headers["accept"]?.contains("text/event-stream") == true else {
                return HTTPResponse(status: 401, headers: [:], body: Data())
            }
            log.withValue { $0.append("\(method) \(r.headers["mcp-session-id"] ?? "-")") }
            if method == "initialize" {
                let n = log.v.filter { $0.hasPrefix("initialize") }.count
                return HTTPResponse.json(["jsonrpc": "2.0", "id": msg["id"], "result": ["protocolVersion": "2025-06-18"]], 200, ["Mcp-Session-Id": "s\(n)"])
            }
            if msg["id"].isNull { return .accepted() }
            if r.headers["mcp-session-id"] == "s1", method == "tools/call" { return HTTPResponse(status: 404, headers: [:], body: Data()) }
            let result: JSON = method == "tools/list" ? ["tools": [["name": "echo", "inputSchema": ["type": "object"]]]]
                : ["content": [["type": "text", "text": J("echo " + msg["params"]["arguments"]["text"].s)]]]
            let progress = #"{"jsonrpc":"2.0","method":"notifications/progress","params":{}}"#
            let body = "event: message\r\ndata: \(progress)\r\n\r\nid: 7\r\ndata: " + (["jsonrpc": "2.0", "id": msg["id"], "result": result] as JSON).dump() + "\r\n\r\n"
            return HTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(body.utf8))
        })
        defer { listener.cancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(listener.port ?? 0)/mcp"))
        let client = MCPClient("sse", client: "test", url: url) { ["Authorization": "Bearer t"] }
        let tools = try await client.remoteTools()
        let out = try await tools[0].call(["text": "hi"])
        XCTAssertEqual(out, "OK: echo\necho hi")
        XCTAssertEqual(log.v, ["initialize -", "notifications/initialized s1", "tools/list s1", "tools/call s1",
                               "initialize -", "notifications/initialized s2", "tools/call s2"])
    }

    func testClientFollowsToolListCursorsOverHTTP() async throws {
        let listener = try await HTTPServer.listen(port: 0, queue: DispatchQueue(label: "mcp.pages.test"), respond: { r in
            let msg = JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? [:]
            if msg["id"].isNull { return .accepted() }
            let result: JSON = switch (msg["method"].s, msg["params"]["cursor"].str) {
            case ("tools/list", nil): ["tools": [["name": "one"]], "nextCursor": "opaque=/+"]
            case ("tools/list", "opaque=/+"): ["tools": [["name": "two"]]]
            default: [:]
            }
            return .json(["jsonrpc": "2.0", "id": msg["id"], "result": result])
        })
        defer { listener.cancel() }
        let client = MCPClient("pages", client: "test", url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(listener.port ?? 0)/mcp")))
        let names = try await client.remoteTools().map(\.name)
        XCTAssertEqual(names, ["one", "two"])
    }

    /// A Streamable HTTP peer that keeps each SSE stream open after its last event. tools/list sends a progress notification, a
    /// request of the server's own that reuses the client's id, then the reply; tools/call sends progress and never replies.
    static let openPeer = """
    import http.server, json, time
    class H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_POST(self):
            m = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            if 'id' not in m:
                self.send_response(202); self.send_header('Content-Length', '0'); self.end_headers(); return
            if m['method'] == 'initialize':
                body = json.dumps({'jsonrpc': '2.0', 'id': m['id'], 'result': {'protocolVersion': '2025-06-18'}}).encode()
                self.send_response(200); self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body); return
            self.send_response(200); self.send_header('Content-Type', 'text/event-stream'); self.end_headers()
            def event(msg): self.wfile.write(('data: ' + json.dumps(msg) + '\\r\\n\\r\\n').encode()); self.wfile.flush()
            if m['method'] == 'tools/list':
                event({'jsonrpc': '2.0', 'method': 'notifications/progress', 'params': {}})
                event({'jsonrpc': '2.0', 'id': m['id'], 'method': 'ping'})
                event({'jsonrpc': '2.0', 'id': m['id'], 'result': {'tools': [{'name': 'wait'}]}})
                time.sleep(30)
            else:
                for _ in range(100):
                    event({'jsonrpc': '2.0', 'method': 'notifications/progress', 'params': {}}); time.sleep(0.2)
    s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
    s.daemon_threads = True
    print(s.server_address[1], flush=True)
    s.serve_forever()
    """

    #if os(macOS)  // the file tools, terminals and programs, which iOS does not have
    func testClientFinishesAtTheReplyWhileTheStreamStaysOpenAndTimesOutWithoutOne() async throws {
        let peer = Process(), out = Pipe()
        peer.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        peer.arguments = ["-u", "-c", Self.openPeer]
        peer.standardOutput = out
        try peer.run()
        defer { peer.terminate() }
        let port = try XCTUnwrap(Int(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmed))
        let client = MCPClient("open", client: "test", url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/mcp")))
        var start = Date()
        let listed = try await client.request("tools/list", timeout: 5)
        XCTAssertEqual(listed["tools"].arr.map { $0["name"].s }, ["wait"])
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "waited for the stream to close")
        start = Date()
        do {
            _ = try await client.request("tools/call", ["name": "wait"], timeout: 1)
            XCTFail("answered without a reply")
        } catch { XCTAssertEqual("\(error)", "open did not answer tools/call within 1s") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "progress events extended the timeout")
    }
    #endif

    func testANewInitializeAfterAFailedHandshakeCarriesNoSessionId() async throws {
        // The first initialize gets session "abandoned", whose notifications/initialized fails. A server refuses an initialize
        // that carries a session id.
        let inits = Locked<[String]>([])
        let listener = try await HTTPServer.listen(port: 0, queue: DispatchQueue(label: "mcp.init.test"), respond: { r in
            let msg = JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? [:], session = r.headers["mcp-session-id"]
            if msg["method"] == "initialize" {
                inits.withValue { $0.append(session ?? "-") }
                if session != nil { return HTTPResponse(status: 400, headers: [:], body: Data()) }
                let id = inits.v.count == 1 ? "abandoned" : "active"
                return .json(["jsonrpc": "2.0", "id": msg["id"], "result": ["protocolVersion": "2025-06-18"]], 200, ["Mcp-Session-Id": id])
            }
            if msg["id"].isNull { return session == "abandoned" ? HTTPResponse(status: 503, headers: [:], body: Data()) : .accepted() }
            return .json(["jsonrpc": "2.0", "id": msg["id"], "result": ["tools": [["name": "echo"]]]])
        })
        defer { listener.cancel() }
        let client = MCPClient("init", client: "test", url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(listener.port ?? 0)/mcp")))
        do {
            _ = try await client.tools()
            XCTFail("the handshake succeeded")
        } catch { XCTAssertTrue("\(error)".contains("MCP HTTP 503"), "\(error)") }
        let names = try await client.remoteTools().map(\.name)
        XCTAssertEqual(names, ["echo"])
        XCTAssertEqual(inits.v, ["-", "-"])
    }

    func testAListingInterruptedByANewSessionStartsOverInThatSession() async throws {
        // Session s1 expires (404) when asked for page two; s2's listing is new-first, then new-last.
        let sessions = Locked(0)
        let listener = try await HTTPServer.listen(port: 0, queue: DispatchQueue(label: "mcp.relist.test"), respond: { r in
            let msg = JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? [:], cursor = msg["params"]["cursor"].str
            if msg["method"] == "initialize" {
                sessions.withValue { $0 += 1 }
                return .json(["jsonrpc": "2.0", "id": msg["id"], "result": ["protocolVersion": "2025-06-18"]], 200, ["Mcp-Session-Id": "s\(sessions.v)"])
            }
            if msg["id"].isNull { return .accepted() }
            if r.headers["mcp-session-id"] == "s1", cursor != nil { return HTTPResponse(status: 404, headers: [:], body: Data()) }
            let name = r.headers["mcp-session-id"] == "s1" ? "old-first" : cursor == nil ? "new-first" : "new-last"
            var page: JSON = ["tools": [["name": J(name)]]]
            if cursor == nil { page["nextCursor"] = "page2" }
            return .json(["jsonrpc": "2.0", "id": msg["id"], "result": page])
        })
        defer { listener.cancel() }
        let client = MCPClient("relist", client: "test", url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(listener.port ?? 0)/mcp")))
        let first = try await client.remoteTools().map(\.name), cached = try await client.remoteTools().map(\.name)
        XCTAssertEqual(first, ["new-first", "new-last"])
        XCTAssertEqual(cached, ["new-first", "new-last"])
        XCTAssertEqual(sessions.v, 2)
    }

    /// A peer whose cursor is its session id. A cursor request in one of the first `expiring` sessions gets 404 (expired);
    /// with `rejectForeign`, a cursor from another session gets an RPC error. Each listing request is logged as "<session>/<cursor>".
    static func pagingPeer(expiring: Int, rejectForeign: Bool, requests: Locked<[String]>) async throws -> HTTPListener {
        let sessions = Locked(0)
        return try await HTTPServer.listen(port: 0, queue: DispatchQueue(label: "mcp.expiry.test"), respond: { r in
            let msg = JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? [:], id = msg["id"]
            if msg["method"] == "initialize" {
                sessions.withValue { $0 += 1 }
                return .json(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18"]], 200, ["Mcp-Session-Id": "s\(sessions.v)"])
            }
            if id.isNull { return .accepted() }
            let session = r.headers["mcp-session-id"] ?? "", cursor = msg["params"]["cursor"].str
            requests.withValue { $0.append("\(session)/\(cursor ?? "-")") }
            if let cursor, cursor != session, rejectForeign {
                return .json(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "cursor belongs to another session"]])
            }
            if cursor == session, sessions.v <= expiring { return HTTPResponse(status: 404, headers: [:], body: Data()) }
            var page: JSON = ["tools": [["name": J(session + (cursor == nil ? "-first" : "-last")), "inputSchema": ["type": "object"]]]]
            if cursor == nil { page["nextCursor"] = J(session) }
            return .json(["jsonrpc": "2.0", "id": id, "result": page])
        })
    }

    func testACursorOfAnExpiredSessionIsNeverSentToTheNewSession() async throws {
        let requests = Locked<[String]>([])
        let listener = try await Self.pagingPeer(expiring: 1, rejectForeign: true, requests: requests)
        defer { listener.cancel() }
        let client = MCPClient("expiry", client: "test", url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(listener.port ?? 0)/mcp")))
        let names = try await client.remoteTools().map(\.name)
        XCTAssertEqual(names, ["s2-first", "s2-last"])
        XCTAssertEqual(requests.v, ["s1/-", "s1/s1", "s2/-", "s2/s2"])
    }

    func testAListingThatTwoSessionsExpireFailsAndCachesNothing() async throws {
        let requests = Locked<[String]>([])
        let listener = try await Self.pagingPeer(expiring: 2, rejectForeign: false, requests: requests)
        defer { listener.cancel() }
        let client = MCPClient("expiry", client: "test", url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(listener.port ?? 0)/mcp")))
        do {
            _ = try await client.remoteTools()
            XCTFail("listed across two expired sessions")
        } catch { XCTAssertEqual("\(error)", "expiry started a new session again while listing tools") }
        XCTAssertEqual(requests.v, ["s1/-", "s1/s1", "s2/-", "s2/s2"])
        let names = try await client.remoteTools().map(\.name)
        XCTAssertEqual(names, ["s3-first", "s3-last"])
    }

    func testMCPServerComponentOffersTheChosenTools() async throws {
        let server = MCPToolServer(name: "hands", instructions: "", registry: ToolRegistry([Self.tool("greet"), Self.tool("wave")]))
        let client = MCPClient("hands", client: "test") { throw SwilError.value("in-process") }
        await client.setTransport { server.handle($0) ?? [:] }
        let c = try await AgentConfiguration.build { MCPServer(client, prefix: "h_", only: ["wave"]) }
        XCTAssertEqual(c.tools.map(\.name), ["h_wave"])
        var broken = [(AgentComponents([MCPServer(client, only: ["wave", "jump"])]), "hands has no tool jump"),
                      (AgentComponents([MCPServer(client), MCPServer(client)]), "duplicate tool names: greet, wave")]
        #if os(macOS)
        broken.append((AgentComponents([MCPServer("ghost", command: "swilchain-no-such-command")]), "ghost's MCP server stopped"))
        #endif
        for (components, message) in broken {
            do {
                _ = try await AgentConfiguration.build { components }
                XCTFail("built: \(message)")
            } catch { XCTAssertEqual("\(error)", message) }
        }
    }
}
