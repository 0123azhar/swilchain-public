// The @AgentBuilder DSL: control flow, composites, order, overrides and the checks that fail a build.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainTools
import XCTest

private struct NoRetriever: Retriever {
    func search(_ q: RetrievalQuery) async throws -> [Document] { [] }
}

private struct Kit: AgentComponent {
    let strict: Bool
    var body: some AgentComponent {
        Instructions("kit")
        if strict { Limits(maxSteps: 2) }
    }
}

final class AgentBuilderTests: XCTestCase {
    static func tool(_ name: String) -> FunctionTool { FunctionTool(name: name, desc: name, params: []) { _ in "OK: \(name)" } }

    func testBuilderListsComponentsInOrderThroughControlFlow() async throws {
        let extra: [any Tool] = [Self.tool("c"), Self.tool("d")], verbose = false
        let maybe: String? = "late"
        let c = try await AgentConfiguration.build {
            Instructions("first")
            Self.tool("a")
            if verbose { Instructions("never") } else { Instructions("second") }
            for t in extra { t }
            ToolRegistry([Self.tool("e")])
            Kit(strict: true)
            if let m = maybe { Instructions(m) }
            if #available(macOS 14, *) { Self.tool("f") }
            [Self.tool("g")]
            Instructions("")
            ModelSettings(model: "m1", temperature: 0.2)
            ModelSettings(model: "m2")
            Limits(toolResultChars: -5)
        }
        XCTAssertEqual(c.instructions, ["first", "second", "kit", "late"])
        XCTAssertEqual(c.tools.map(\.name), ["a", "c", "d", "e", "f", "g"])
        XCTAssertEqual(c.model, "m2")
        XCTAssertEqual(c.temperature, 0.2)
        XCTAssertEqual(c.maxSteps, 2)
        XCTAssertEqual(c.toolResultChars, 0)
        let empty = try await AgentConfiguration.build {}
        XCTAssertTrue(empty.tools.isEmpty && empty.instructions.isEmpty && empty.retrieval == nil)
    }

    func testBuildFailsOnDuplicateToolsAndSecondSingletons() async throws {
        await assertBuildFails("duplicate tool names: a") { Self.tool("a"); Self.tool("b"); Self.tool("a"); Self.tool("a") }
        await assertBuildFails("a tool has an empty name") { Self.tool("") }
        await assertBuildFails("an agent takes one Retrieval") { Retrieval(NoRetriever()); Retrieval(NoRetriever(), scopes: ["x"]) }
        let kv = KVConversationMemory(store: DictStore())
        await assertBuildFails("an agent takes one History") { History(kv); History(kv) }
        await assertBuildFails("an agent takes one Tracing") { Tracing(NoopTracer()); Tracing(NoopTracer()) }
    }

    private func assertBuildFails(_ message: String, @AgentBuilder _ components: () -> AgentComponents, line: UInt = #line) async {
        do {
            _ = try await AgentConfiguration.build(components)
            XCTFail("built", line: line)
        } catch { XCTAssertEqual("\(error)", message, line: line) }
    }
}
