@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainTools

/// Call `serve()` on the returned server to handle newline-delimited JSON-RPC on standard input.
func makeGreetingServer() -> MCPToolServer {
    let greet = FunctionTool(name: "greet", desc: "Greet someone by name",
                             params: [.s("name", max: 80)], hints: .init(readOnly: true)) { args in
        "OK: Hello, \(args["name"].s)!"
    }
    return MCPToolServer(name: "greeter", instructions: "Use greet to say hello.", registry: ToolRegistry([greet]))
}
