import SwilChainAgents
import SwilChainCore
import SwilChainMCP

/// A researcher built from components: instructions, an MCP server's tools, a calculator it delegates to, and a step limit.
/// Pass `MCPServer("notes", command: …)` in place of a client to start a real server.
func makeResearcher(using model: any LLM, notes: MCPClient) async throws -> ToolAgent {
    let calculator = try await ToolAgent(name: "calculator", llm: model) {
        Instructions("You do arithmetic. Use add for every sum.")
        FunctionTool(name: "add", desc: "Add two numbers", params: [ToolParam(name: "a", type: "number"), ToolParam(name: "b", type: "number")],
                     hints: ToolHints(readOnly: true)) { args in
            "OK: \((args["a"].optDbl ?? 0) + (args["b"].optDbl ?? 0))"
        }
    }
    return try await ToolAgent(name: "researcher", llm: model) {
        Instructions("You are a researcher. Answer briefly.")
        MCPServer(notes, prefix: "notes_")
        SubAgent(calculator, description: "Does arithmetic exactly.")
        Limits(maxSteps: 6)
    }
}

/// In an app the tools often change something on the main actor, such as the model of a view. The agent is built right there, and its tools hop back.
@MainActor final class Cart {
    private(set) var items: [String] = []
    struct Item: ToolArguments { var name: String }

    func agent(using model: any LLM) async throws -> ToolAgent {
        try await ToolAgent(name: "cart", llm: model) {
            Instructions("Put what the user asks for into the cart.")
            TypedTool(name: "add", description: "Puts one thing into the cart") { (item: Item) in await self.add(item.name) }
        }
    }

    private func add(_ name: String) -> String {
        items.append(name)
        return "OK: \(items.count) in the cart"
    }
}
