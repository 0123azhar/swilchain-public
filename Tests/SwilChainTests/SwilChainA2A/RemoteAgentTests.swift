// RemoteAgent: discovering an A2A agent's card while an agent is built, and calling it as a tool.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

private actor Lookout: Agent {
    nonisolated let name = "lookout"
    func respond(_ input: AgentInput) async throws -> AgentOutput { AgentOutput(text: "seen: \(input.text)", engine: name) }
}

final class RemoteAgentTests: XCTestCase {
    func testRemoteAgentDiscoversTheCardAndAnswersAsATool() async throws {
        let server = A2AServer(card: A2ACard(name: "Look Out", description: "Watches the harbor.", skills: []), agent: Lookout())
        let listener = try await server.listen(port: 0, queue: DispatchQueue(label: "remote.agent.test"))
        defer { listener.cancel() }
        let c = try await AgentConfiguration.build { RemoteAgent(discover: "http://127.0.0.1:\(listener.port ?? 0)") }
        let tool = try XCTUnwrap(c.tools.first)
        XCTAssertEqual([tool.name, tool.description], ["a2a_look_out", "Watches the harbor."])
        let out = try await tool.call(["message": "ships?"])
        XCTAssertTrue(out.hasPrefix("OK: a2a_look_out context ") && out.hasSuffix("\nseen: ships?"), out)
        do {
            _ = try await AgentConfiguration.build { RemoteAgent(discover: "http://127.0.0.1:1") }
            XCTFail("built without an agent")
        } catch {}
    }
}
