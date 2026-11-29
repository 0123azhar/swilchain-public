// RemoteAgent: a remote A2A agent in an @AgentBuilder closure, offered to the model as an A2ARemoteTool. With `discover`, the
// agent card is fetched while the agent is built, so an unreachable agent fails the build, not the first turn.
import Foundation
@_spi(Internal) import SwilChainCore

/// A remote A2A agent that the model can send messages to, offered as an ``A2ARemoteTool``.
public struct RemoteAgent: AgentComponent {
    enum Source: Sendable {
        case tool(A2ARemoteTool)
        case discover(base: String, name: String?, headers: @Sendable () -> [String: String], transport: A2AClient.Transport)
    }
    let source: Source

    /// Offers the agent behind `client` as a tool named `name`; `description` tells the model when to use it.
    public init(_ client: A2AClient, name: String, description: String) {
        source = .tool(A2ARemoteTool(client: client, name: name, description: description))
    }

    /// Discovers the agent from its card at `base`/.well-known/agent-card.json when the agent is built. The tool is named
    /// `a2a_<card name>` unless `name` is given, and described by the card. `headers` are resolved for each request.
    public init(discover base: String, name: String? = nil, headers: @escaping @Sendable () -> [String: String] = { [:] },
                transport: @escaping A2AClient.Transport = A2AClient.http) {
        source = .discover(base: base, name: name, headers: headers, transport: transport)
    }

    /// Adds the tool; with `discover`, fetches the card first and throws when it is missing or has no JSON-RPC interface.
    public func apply(to configuration: inout AgentConfiguration) async throws {
        switch source {
        case .tool(let tool): configuration.tools.append(tool)
        case .discover(let base, let name, let headers, let transport):
            let card = try await A2AClient.card(base: base, headers: headers(), transport: transport)
            let client = try A2AClient(card: card, headers: headers, transport: transport)
            configuration.tools.append(A2ARemoteTool(client: client, card: card, name: name))
        }
    }
}
