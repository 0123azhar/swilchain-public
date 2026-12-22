@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainHTTP
@testable @_spi(Internal) import SwilChainMCP
import XCTest

/// fw/06-mcp: SwilChainMCP serves any ToolRegistry over JSON-RPC 2.0 (stdio lines and HTTP bodies), and MCPClient exposes an
/// outside server's tools as Tool values. The studio's MCPServer and OwnerMCP are configurations of the same server (goldens).
final class MCPFrameworkTests: Base {
    let reg = ToolRegistry([FunctionTool(name: "echo", desc: "Echo q", params: [.s("q"), .i("k", 0...3)], hints: .init(readOnly: true)) { a in
        "OK: \(a["q"].s) \(a["k"].int)"
    }])

    func testRegistryServerAnswersEveryMethod() throws {
        let server = MCPToolServer(name: "demo", instructions: "Demo tools.", registry: reg)
        let ini = server.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]])!
        XCTAssertEqual(ini["result"]["serverInfo"], ["name": "demo", "version": "1"])
        XCTAssertEqual(ini["result"]["protocolVersion"].s, MCPToolServer.protocolVersion)
        XCTAssertNil(server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]))
        let list = server.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])!["result"]["tools"].arr
        XCTAssertEqual(list.map { $0["name"].s }, ["echo"])
        XCTAssertEqual(list[0]["annotations"]["readOnlyHint"], true)
        XCTAssertEqual(list[0]["inputSchema"]["required"].strings, ["q"])
        let ok = server.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "echo", "arguments": ["q": "hi", "k": 9]]])!
        XCTAssertEqual(ok["result"]["content"][0]["text"].s, "OK: hi 3")                  // clamped at dispatch
        XCTAssertEqual(ok["result"]["isError"], false)
        let bad = server.handle(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "echo"]])!
        XCTAssertEqual(bad["result"]["content"][0]["text"].s, "FAIL: echo: missing argument 'q'")
        XCTAssertEqual(bad["result"]["isError"], true)
        XCTAssertEqual(server.handle(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "nope"]])!["error"]["code"], -32602)
        XCTAssertEqual(server.handle(["jsonrpc": "2.0", "id": 6, "method": "nope"])!["error"]["code"], -32601)
    }

    func testStdioLinesAndHTTPBodies() throws {
        let server = MCPToolServer(name: "demo", instructions: "", registry: reg)
        XCTAssertNil(server.handleLine("  "))
        XCTAssertEqual(server.handleLine("{"), #"{"error":{"code":-32700,"message":"parse error"},"id":null,"jsonrpc":"2.0"}"#)
        XCTAssertEqual(JSON.parse(server.handleLine(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#)!)?["id"], 7)
        func post(_ s: String) -> HTTPResponse { server.http(HTTPRequest(method: "POST", path: "/mcp", body: Data(s.utf8))) }
        XCTAssertEqual(post("{").status, 400)
        XCTAssertEqual(post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).status, 202)
        let batch = post(#"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"x"},{"jsonrpc":"2.0","id":2,"method":"ping"}]"#)
        XCTAssertEqual(batch.status, 200)
        XCTAssertEqual(JSON.parse(String(decoding: batch.body, as: UTF8.self))?.arr.map { $0["id"].int }, [1, 2])
    }

    // Wire JSON: a number outside RFC 8259's grammar is a JSON-RPC parse error, on both transports.
    func testANonJSONNumberIsAParseError() {
        let server = MCPToolServer(name: "demo", instructions: "", registry: reg)
        let parseError = #"{"error":{"code":-32700,"message":"parse error"},"id":null,"jsonrpc":"2.0"}"#
        XCTAssertEqual(server.handleLine(#"{"jsonrpc":"2.0","id":01,"method":"ping"}"#), parseError)
        XCTAssertEqual(server.handleLine(#"{"jsonrpc":"2.0","id":.5,"method":"ping"}"#), parseError)
        XCTAssertEqual(JSON.parse(server.handleLine(#"{"jsonrpc":"2.0","id":7,"method":"ping","params":{"x":1e-05}}"#)!)?["id"], 7)
        let post = server.http(HTTPRequest(method: "POST", path: "/mcp", body: Data(#"{"jsonrpc":"2.0","id":+1,"method":"ping"}"#.utf8)))
        XCTAssertEqual(post.status, 400)
    }

    // A host that ran a command through `Sh` ignores SIGPIPE. There, a reply to a client that had gone raised an Objective-C exception
    // nobody could catch, so the host aborted instead of returning from serve().
    func testServingEndsWhenTheClientHasGone() throws {
        let client = Pipe(), asked = Locked(0)
        _ = fcntl(client.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try client.fileHandleForReading.close()
        MCPToolServer(name: "demo", instructions: "", registry: reg).serve(to: client.fileHandleForWriting) {
            asked.v += 1
            return asked.v < 3 ? #"{"jsonrpc":"2.0","id":1,"method":"ping"}"# : nil
        }
        XCTAssertEqual(asked.v, 1)
    }

    func testRemoteToolsAreToolValues() async throws {
        let sent = Locked<[JSON]>([])
        let client = MCPClient("Demo", client: "test") { ("/usr/bin/false", [], nil) }
        await client.setTransport { m in
            sent.v.append(m)
            switch m["method"].s {
            case "tools/list": return ["result": ["tools": [["name": "look", "description": "Look", "annotations": ["readOnlyHint": true],
                                                             "inputSchema": ["type": "object", "required": ["path"]]]]]]
            default: return ["result": ["content": [["type": "text", "text": J("saw \(m["params"]["arguments"]["path"].s)")]],
                                        "isError": .bool(m["params"]["arguments"]["path"].s == "bad")]]
            }
        }
        let tools = try await client.remoteTools(prefix: "demo_")
        XCTAssertEqual(tools.map(\.name), ["demo_look"])
        XCTAssertTrue(tools[0].hints.readOnly)
        let reg = ToolRegistry(tools)
        let good = try await reg.invoke("demo_look", ["path": "a"])
        XCTAssertEqual(good, ToolDispatch.fmt(true, "look", "saw a"))
        let bad = try await reg.invoke("demo_look", ["path": "bad"])
        XCTAssertTrue(bad.hasPrefix("FAIL: look: saw bad"))
        do { _ = try await reg.invoke("demo_look", [:]); XCTFail("missing path") } catch {}                               // the remote schema's required still applies
        XCTAssertEqual(sent.v.last?["params"]["name"], "look")
    }
}
