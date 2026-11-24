import Foundation
@_spi(Internal) import SwilChainA2A
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP

private actor Lookout: Agent {
    nonisolated let name = "lookout"

    func respond(_ input: AgentInput) async throws -> AgentOutput {
        AgentOutput(text: "Lookout received: \(input.text)", engine: name)
    }
}

private actor Captain: Agent {
    nonisolated let name = "captain"
    let lookout: A2ARemoteAgent

    init(endpoint: String) {
        lookout = A2ARemoteAgent(name: "lookout", client: A2AClient(url: endpoint))
    }

    func respond(_ input: AgentInput) async throws -> AgentOutput {
        let reply = try await lookout.respond(input)
        return AgentOutput(text: "Captain's log — \(reply.text)", engine: name)
    }
}

/// Runs both agents locally, exchanging A2A messages over a loopback HTTP connection.
func harborReport() async throws -> String {
    let card = A2ACard(name: "lookout", description: "Acknowledges the captain's messages.", skills: [])
    let server = A2AServer(card: card, agent: Lookout())
    let listener = try await server.listen(port: 0, queue: DispatchQueue(label: "harbor.a2a"))
    defer { listener.cancel() }
    guard let port = listener.port else { throw SwilError.transport("Missing listener port") }

    let captain = Captain(endpoint: "http://127.0.0.1:\(port)\(card.path)")
    return try await captain.respond(AgentInput(text: "Report in.", thread: "watch")).text
}
