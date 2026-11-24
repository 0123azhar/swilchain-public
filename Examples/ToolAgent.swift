@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainCore

/// Gives a model one local tool and asks it to convert a temperature.
func convertTemperature(using model: any LLM) async throws -> AgentOutput {
    let fahrenheit = FunctionTool(
        name: "fahrenheit", desc: "Convert Celsius to Fahrenheit",
        params: [ToolParam(name: "celsius", type: "number")],
        hints: ToolHints(readOnly: true)
    ) { args in
        guard let celsius = args["celsius"].optDbl else { throw SwilError.value("Expected a temperature") }
        return "OK: \(celsius * 1.8 + 32) °F"
    }
    let agent = ToolAgent(name: "thermometer", llm: model, tools: [fahrenheit])
    return try await agent.respond(AgentInput(text: "Use fahrenheit to convert 20 °C.", thread: "weather"))
}
