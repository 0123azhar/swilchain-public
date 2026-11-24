// Router and RouterAgent: skip reasons, tie-breaks, hand-off to the best agent.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainTrace
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
import XCTest
import os

final class RouterTests: Base {
    func testRouterSkipsWithReasonsAndBreaksTiesByName() {
        let r = Router.route(["a", "b", "c", "d"]) { $0 == "a" ? .skip("busy") : .score($0 == "d" ? 0.1 : 0.5) }
        XCTAssertEqual(r, Routing(chosen: "c", scores: ["b": 0.5, "c": 0.5, "d": 0.1], skipped: ["a: busy"]))
        XCTAssertNil(Router.route(["a"]) { _ in .skip("no") }.chosen)
        XCTAssertEqual(Router.best([("x", 1.0), ("y", 2.0), ("z", 2.0), ("w", nil)]) { $0.1 }?.0, "y")   // the first best wins
    }

    actor Echo: Agent {
        nonisolated let name: String
        init(_ name: String) { self.name = name }
        func respond(_ input: AgentInput) async throws -> AgentOutput { AgentOutput(text: "\(name): \(input.text)", engine: "echo") }
    }

    func testRouterAgentHandsEachInputToTheBestAgent() async throws {
        let router = RouterAgent(name: "front", agents: [Echo("code"), Echo("docs")]) { input, name in
            input.text.contains("bug") ? (name == "code" ? .score(1) : .skip("not code")) : .score(name == "docs" ? 1 : 0)
        }
        let out = try await router.respond(AgentInput(text: "fix the bug", thread: "t"))
        XCTAssertEqual(out.text, "code: fix the bug")
        XCTAssertEqual(out.data?["routed_to"], "code")
        XCTAssertEqual(out.data?["routing"]["skipped"], ["docs: not code"])
        let none = RouterAgent(name: "front", agents: [Echo("code")]) { _, _ in .skip("off") }
        do { _ = try await none.respond(AgentInput(text: "x", thread: "t")); XCTFail("routed") } catch {
            XCTAssertEqual("\(error)", "front: no eligible agent: code: off")
        }
    }
}
