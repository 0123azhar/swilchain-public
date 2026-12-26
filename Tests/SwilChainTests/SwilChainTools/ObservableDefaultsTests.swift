// Observable 0.3.x defaults, checked where a client or a model sees them: the User-Agent the built-in downloaders send (captured
// by a loopback server) and the term_* descriptions an MCP tools/list advertises. Studio's frozen MCP fixtures hold the same text.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainTools
import XCTest

final class ObservableDefaultsTests: Base {
    static let accept = "text/html,text/plain,application/json;q=0.9,*/*;q=0.5"
    static let page = "<html><title>Guide</title><p>" + String(repeating: "Write a checkpoint often. ", count: 10) + "</p></html>"

    /// Runs `body` against a loopback page and returns the lowercase headers of each request it sent.
    func headersSent(_ body: (String) throws -> Void) throws -> [[String: String]] {
        let seen = Locked<[[String: String]]>([])
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "observable.defaults")) { request in
            seen.withValue { $0.append(request.headers) }
            return .html(Self.page)
        }
        defer { listener.cancel() }
        try body("http://127.0.0.1:\(try XCTUnwrap(listener.port))/guide")
        return seen.v
    }

    // MARK: WebTools

    func testWebToolsDefaultFetcherSendsItsUserAgent() throws {
        let stored: WebTools.Fetch = WebTools.httpFetch          // the 0.3.x call site: a stored Fetch value
        var reply: (status: Int, data: Data)?
        let sent = try headersSent { reply = try stored($0) }
        XCTAssertEqual(reply?.status, 200)
        XCTAssertEqual(reply.map { String(decoding: $0.data, as: UTF8.self) }, Self.page)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["user-agent"], "Mozilla/5.0 (Macintosh) GameStudio/1")
        XCTAssertEqual(sent.first?["accept"], Self.accept)
    }

    func testWebToolsFetcherWithChosenUserAgentKeepsTheBuiltInDownloader() throws {
        let fetch = WebTools.httpFetch(userAgent: "MyAgent/2.1 (+https://example.com/bot)")
        var reply: (status: Int, data: Data)?
        let sent = try headersSent { reply = try fetch($0) }
        XCTAssertEqual(reply?.status, 200)
        XCTAssertEqual(reply.map { String(decoding: $0.data, as: UTF8.self) }, Self.page)
        XCTAssertEqual(sent.first?["user-agent"], "MyAgent/2.1 (+https://example.com/bot)")
        XCTAssertEqual(sent.first?["accept"], Self.accept)
        _ = WebTools(fetch: fetch)                                // accepted wherever a Fetch is
    }

    // MARK: WebDocumentLoader

    func testRAGLoaderDefaultUserAgentAndOverride() throws {
        let byDefault = try headersSent { _ = try WebDocumentLoader(approvedDomains: { ["127.0.0.1"] }).load($0) }
        XCTAssertEqual(byDefault.first?["user-agent"], "swilchain-rag/0.1")
        let chosen = try headersSent { _ = try WebDocumentLoader(approvedDomains: { ["127.0.0.1"] }, userAgent: "studio-rag/0.2").load($0) }
        XCTAssertEqual(chosen.first?["user-agent"], "studio-rag/0.2")
    }

    // MARK: AgentTerm

    static let termDescriptions: [String: String] = [
        "term_run": "Run a shell command (zsh) in the app's folder in Studio's terminal. Sandboxed: writes only inside the app folder, "
            + "no git commits, network off unless the owner enabled it. Waits wait_s (default 60, max 600); a command still running is kept as a "
            + "session for term_read/term_write/term_stop. Output is the last `lines` lines (default 40).",
        "term_read": "Wait up to wait_s (default 30) for a running session and return its new output; without session, list the running ones.",
        "term_write": "Type into a running session: text is sent as typed (\\n presses Return); key sends one of enter, tab, escape, "
            + "up, down, left, right, backspace, ctrl-c (any ctrl-letter). Returns the new output.",
        "term_stop": "Stop a running terminal session.",
    ]

    /// The name → description pairs a tools/list over `tools` advertises.
    func advertised(_ tools: [FunctionTool]) throws -> [String: String] {
        let server = MCPToolServer(name: "term", instructions: "", registry: ToolRegistry(tools))
        let listed = try XCTUnwrap(server.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"]))["result"]["tools"].arr
        return Dictionary(uniqueKeysWithValues: listed.map { ($0["name"].s, $0["description"].s) })
    }

    #if os(macOS)  // the file tools, terminals and programs, which iOS does not have
    func testTermToolsAdvertiseTheSameDescriptionsFromFactoryAndInstance() async throws {
        let term = AgentTerm(root: tmp, sandbox: Sandbox { SandboxPolicy(enabled: false) })
        let asked = Locked(0)
        let factory = AgentTerm.tools { asked.withValue { $0 += 1 }; return term }   // the trailing-closure call site
        XCTAssertEqual(factory.map(\.name), ["term_run", "term_read", "term_write", "term_stop"])
        XCTAssertEqual(asked.v, 0, "the terminal is resolved on first use, not when the tools are built")
        XCTAssertEqual(try advertised(factory), Self.termDescriptions)
        XCTAssertEqual(try advertised(term.tools), Self.termDescriptions)

        let ran = try await ToolRegistry(factory).invoke("term_run", ["command": "echo hi"])
        XCTAssertEqual(ran, "OK: exit 0\nhi")
        XCTAssertEqual(asked.v, 1)
        let listed = try await ToolRegistry(term.tools).invoke("term_read", [:])
        XCTAssertEqual(listed, "OK: no sessions running")
    }
    #endif
}
