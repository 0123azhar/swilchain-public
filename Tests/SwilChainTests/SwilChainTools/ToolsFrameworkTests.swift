@_spi(Internal) import SwilChainTools
import XCTest

/// fw/05-tools: SwilChainTools stands alone. Tools are values in a registry with one dispatch path, and the file, terminal and web
/// implementations take their folder, sandbox policy, log and fetcher as injected values (no studio config).
final class ToolsFrameworkTests: Base {
    func testRegistryChecksRequiredArgumentsThenBoundsThenCalls() throws {
        var reg = ToolRegistry([FunctionTool(name: "count", desc: "d", params: [.s("q"), .i("k", 0...8)]) { a in "OK: \(a["q"].s) \(a["k"].int)" }])
        reg.register(FunctionTool(name: "count", desc: "shadowed", params: []) { _ in "FAIL: second" })
        XCTAssertEqual(reg.names, ["count", "count"])
        XCTAssertEqual(try reg.invoke("count", ["q": "x", "k": .int(Int.max)]), "OK: x 8")
        XCTAssertThrowsError(try reg.invoke("count", ["k": 1])) { XCTAssertEqual("\($0)", "missing argument 'q'") }
        XCTAssertThrowsError(try reg.invoke("nope", [:])) { XCTAssertEqual("\($0)", "unknown tool nope") }
        XCTAssertThrowsError(try reg.invoke("count", ["q": J(String(repeating: "x", count: ToolDispatch.maxText + 1))]))
        XCTAssertEqual(reg.only([]).names, [])
        XCTAssertEqual(reg.specs.first?.inputSchema.json["required"].strings, ["q"])
        XCTAssertNil(reg.specs.first?.inputSchema.json["properties"]["k"]["minimum"].str)    // bounds are enforced, never advertised
    }

    func testFileToolsStayInsideTheWorkspaceAndAskBeforeWriting() throws {
        let ws = Workspace(root: tmp) { r in if !r.hasPrefix("docs/") { throw SwilError.value("\(r) is read-only") } }
        let reg = ToolRegistry(AgentFiles.tools(ws))
        XCTAssertEqual(reg.names, ["file_read", "file_list", "file_search", "file_write", "file_edit"])
        XCTAssertTrue(try reg.invoke("file_write", ["path": "docs/a.md", "content": "one\ntwo"]).hasPrefix("OK: created docs/a.md"))
        XCTAssertEqual(try reg.invoke("file_read", ["path": "docs/a.md", "offset": .int(Int.min)]), "OK: docs/a.md lines 1-2 of 2\n1\tone\n2\ttwo")
        XCTAssertThrowsError(try reg.invoke("file_write", ["path": "a.swift", "content": "x"])) { XCTAssertEqual("\($0)", "a.swift is read-only") }
        XCTAssertThrowsError(try ws.path("../x")) { XCTAssertEqual("\($0)", "path escapes the repository") }
        XCTAssertThrowsError(try ws.path(".GIT/config")) { XCTAssertEqual("\($0)", "git internals are off limits") }
        XCTAssertTrue(Glob.rx("App/**/*View.swift").test("App/A/B/MainView.swift"))
    }

    // offset near Int.max overflowed `from + n - 1` and trapped, killing the role MCP server.
    func testReadHugeOffsetIsAnErrorNotACrash() throws {
        let f = Files.join(tmp, "a.txt")
        try Files.write(f, "one\ntwo\n")
        XCTAssertEqual(try AgentFiles.read(f, "a.txt", offset: Int.max), "FAIL: a.txt has 2 lines")
    }

    func testSandboxProfileFollowsItsPolicy() {
        let policy = Locked(SandboxPolicy(writeDirs: ["~/extra-w"], readDenied: ["/private/var/host-data"]))
        let box = Sandbox { policy.v }
        let p = box.profile(root: tmp)
        XCTAssertTrue(p.contains("(subpath \"\(NSHomeDirectory())/extra-w\")") && p.contains("/private/var/host-data") && p.contains("deny network-outbound"), p)
        policy.v.network = true
        XCTAssertFalse(box.profile(root: tmp).contains("network-outbound"))
        policy.v.enabled = false
        XCTAssertEqual(box.shell("pwd", root: tmp), ["/bin/zsh", "-c", "pwd"])
    }

    func testWebToolsUseTheInjectedFetcherAndSearchURL() throws {
        let asked = Locked<[String]>([])
        let web = WebTools(fetch: { asked.v.append($0); return (200, Data("<p>hi sk-abcdefghijklmnopqrstuv</p>".utf8)) }, searchURL: { "https://s.example.com/?q=" })
        let page = try ToolRegistry(web.tools).invoke("web_fetch", ["url": "https://example.com/"])
        XCTAssertTrue(page.hasSuffix("hi <redacted>"), page)
        XCTAssertTrue(try web.search("a b").hasPrefix("FAIL: no results"))
        XCTAssertEqual(asked.v, ["https://example.com/", "https://s.example.com/?q=a%20b"])
        XCTAssertThrowsError(try web.fetch("http://10.0.0.1/"))
    }

    func testTerminalLogsThroughItsInjectedSink() throws {
        let lines = Locked<[String]>([])
        let term = AgentTerm(root: tmp, sandbox: Sandbox { SandboxPolicy(enabled: false) }, log: { lines.v.append($0) })
        XCTAssertEqual(try ToolRegistry(term.tools).invoke("term_run", ["command": "echo hi", "lines": .int(Int.max)]), "OK: exit 0\nhi")
        XCTAssertEqual(lines.v.first, "🖥 $ echo hi")
        XCTAssertTrue(lines.v.last?.hasPrefix("🖥 exit 0") == true)
    }
}
