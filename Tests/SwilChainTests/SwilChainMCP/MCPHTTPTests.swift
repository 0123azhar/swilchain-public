// MCPClient over Streamable HTTP (JSON and SSE replies, session ids, an expired session) and the MCPServer component.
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

    func testMCPServerComponentOffersTheChosenTools() async throws {
        let server = MCPToolServer(name: "hands", instructions: "", registry: ToolRegistry([Self.tool("greet"), Self.tool("wave")]))
        let client = MCPClient("hands", client: "test") { throw SwilError.value("in-process") }
        await client.setTransport { server.handle($0) ?? [:] }
        let c = try await AgentConfiguration.build { MCPServer(client, prefix: "h_", only: ["wave"]) }
        XCTAssertEqual(c.tools.map(\.name), ["h_wave"])
        for (components, message) in [(AgentComponents([MCPServer(client, only: ["wave", "jump"])]), "hands has no tool jump"),
                                      (AgentComponents([MCPServer(client), MCPServer(client)]), "duplicate tool names: greet, wave"),
                                      (AgentComponents([MCPServer("ghost", command: "swilchain-no-such-command")]), "ghost's MCP server stopped")] {
            do {
                _ = try await AgentConfiguration.build { components }
                XCTFail("built: \(message)")
            } catch { XCTAssertEqual("\(error)", message) }
        }
    }
}
