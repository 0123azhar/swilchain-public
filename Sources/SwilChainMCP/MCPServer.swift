// MCPServer: an MCP server's tools in an @AgentBuilder closure. Building the agent starts or connects to the server and lists
// its tools, so a missing or broken server fails the build, not the first turn.
import Foundation
@_spi(Internal) import SwilChainCore

/// The tools of an MCP server, offered to the model.
public struct MCPServer: AgentComponent {
    /// The client the tools call.
    public let client: MCPClient
    /// Put before each tool's name, to keep the tools of two servers apart.
    public let prefix: String
    /// The server's tool names to offer (without the prefix); nil offers all of them.
    public let only: Set<String>?
    /// Seconds each tool call may take.
    public let timeout: Double

    /// Offers the tools of the server behind `client`.
    public init(_ client: MCPClient, prefix: String = "", only: Set<String>? = nil, timeout: Double = 120) {
        self.client = client
        self.prefix = prefix
        self.only = only
        self.timeout = timeout
    }

    /// A server that speaks MCP on stdio, started as `command` (found through `PATH` by `/usr/bin/env`) with `arguments`.
    /// `environment` is added to this process's environment.
    @available(iOS, unavailable, message: "iOS lets no app start a server program. Give the server's url instead.")
    public init(_ name: String, command: String, arguments: [String] = [], environment: [String: String]? = nil, prefix: String = "",
                only: Set<String>? = nil, timeout: Double = 120) {
        self.init(MCPClient(name, client: "swilchain") { ("/usr/bin/env", [command] + arguments, environment) },
                  prefix: prefix, only: only, timeout: timeout)
    }

    /// A server at `url` that speaks MCP's Streamable HTTP transport. `headers` are resolved for each request.
    public init(_ name: String, url: URL, headers: @escaping @Sendable () -> [String: String] = { [:] }, prefix: String = "",
                only: Set<String>? = nil, timeout: Double = 120) {
        self.init(MCPClient(name, client: "swilchain", url: url, headers: headers), prefix: prefix, only: only, timeout: timeout)
    }

    /// Lists the server's tools; throws when the server fails or lacks a tool named in `only`.
    public func apply(to configuration: inout AgentConfiguration) async throws {
        let tools = try await client.remoteTools(prefix: prefix, timeout: timeout)
        if let only {
            let missing = only.subtracting(tools.map(\.remoteName))
            if !missing.isEmpty { throw SwilError.value("\(client.label) has no tool \(missing.sorted().joined(separator: ", "))") }
        }
        configuration.tools += tools.filter { only?.contains($0.remoteName) ?? true }
    }
}
