// AgentTerm actor answers with the same texts as the tools.
#if os(macOS)  // these start programs or use the file tools, which iOS does not have
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

final class AgentTermTests: Base {
    func testAgentTermActorAnswersWithTheSameTexts() async throws {
        let term = AgentTerm(root: tmp, sandbox: Sandbox { SandboxPolicy(enabled: false) })
        let ran = await term.run("echo hi", lines: 200)
        XCTAssertEqual(ran, "OK: exit 0\nhi")
        let read = await term.read(9)
        XCTAssertEqual(read, "FAIL: no session 9 (none are running)")
        let listed = await term.list()
        XCTAssertEqual(listed, "OK: no sessions running")
        let tool = try await ToolRegistry(term.tools).invoke("term_run", ["command": "echo hi", "lines": 200])
        XCTAssertEqual(tool, "OK: exit 0\nhi")
    }
}
#endif
