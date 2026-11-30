// Deterministic routing: a gating function scores each candidate (or skips it with a reason) and the best one is chosen.
// The scores, the skip reasons and the choice are returned whole, so a caller can persist why it routed where it did.
// RouterAgent applies the same rule to agents: each input goes to the best-scoring one of its agents.
import Foundation
@_spi(Internal) import SwilChainCore

/// One candidate's verdict: skipped with a reason, or eligible with a score (higher is better).
public enum RouteVerdict: Sendable, Equatable {
    /// Exclude the candidate with a reason.
    case skip(String)
    /// Rank the candidate by this score, with larger values preferred.
    case score(Double)
}

/// The selected candidate and the evidence behind the choice.
public struct Routing: Sendable, Equatable {
    /// The highest score; equal scores go to the greater name. nil when every candidate was skipped.
    public var chosen: String?
    /// Scores for candidates eligible for selection, keyed by name.
    public var scores: [String: Double]
    /// "<name>: <reason>", in candidate order.
    public var skipped: [String]

    /// Records a routing decision including excluded candidates.
    public init(chosen: String?, scores: [String: Double], skipped: [String]) {
        self.chosen = chosen
        self.scores = scores
        self.skipped = skipped
    }
}

/// Selects the highest-scoring eligible candidate.
public enum Router: Sendable {
    /// Judge every candidate in order and choose the best eligible one.
    public static func route(_ candidates: [String], _ judge: (String) throws -> RouteVerdict) rethrows -> Routing {
        var scores: [String: Double] = [:], skipped: [String] = []
        for c in candidates {
            switch try judge(c) {
            case .skip(let why): skipped.append("\(c): \(why)")
            case .score(let s): scores[c] = s
            }
        }
        return Routing(chosen: scores.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key, scores: scores, skipped: skipped)
    }

    /// The first item with the highest score; nil scores are not eligible. nil when nothing is eligible.
    public static func best<T>(_ items: [T], _ score: (T) throws -> Double?) rethrows -> T? {
        var best: (T, Double)?
        for item in items {
            guard let s = try score(item) else { continue }
            if best == nil || s > best!.1 { best = (item, s) }
        }
        return best?.0
    }
}

/// An agent that hands each input to the best-scoring of its agents (by `Router.route` over their names) and answers with
/// that agent's output. `data` of the output gains "routed_to" and "routing" (scores and skips). Routing adds no agent level
/// and no queue: the chosen agent's turn sees the caller's ``AgentContext`` depth plus one and the input's thread, and inputs
/// that arrive together run together unless the caller serialises them.
public actor RouterAgent: Agent {
    public nonisolated let name: String
    let agents: [String: any Agent]
    let order: [String]
    let judge: @Sendable (AgentInput, String) -> RouteVerdict

    /// `agents` keep their order for skip reasons; a later agent with a name already seen is ignored.
    public init(name: String, agents: [any Agent], judge: @escaping @Sendable (AgentInput, String) -> RouteVerdict) {
        self.name = name
        var byName: [String: any Agent] = [:], order: [String] = []
        for a in agents where byName[a.name] == nil { byName[a.name] = a; order.append(a.name) }
        self.agents = byName
        self.order = order
        self.judge = judge
    }

    public func respond(_ input: AgentInput) async throws -> AgentOutput {
        let (agent, label) = try pick(input)
        return label(try await agent.respond(input))
    }

    /// The chosen agent's stream, its output labelled as ``respond(_:)`` labels it.
    public nonisolated func stream(_ input: AgentInput) -> AsyncThrowingStream<AgentEvent, Error> {
        agentEvents { c in
            let (agent, label) = try self.pick(input)
            for try await e in agent.stream(input) {
                if case .done(let out) = e { c.yield(.done(label(out))) } else { c.yield(e) }
            }
        }
    }

    /// The agent that answers `input`, and what labels its output with the routing.
    nonisolated func pick(_ input: AgentInput) throws -> (any Agent, @Sendable (AgentOutput) -> AgentOutput) {
        let r = Router.route(order) { judge(input, $0) }
        guard let pick = r.chosen, let agent = agents[pick] else {
            throw SwilError.runtime("\(name): no eligible agent: " + r.skipped.joined(separator: "; "))
        }
        let routing: JSON = ["scores": .object(r.scores.mapValues { .double($0) }), "skipped": .array(r.skipped.map { .string($0) })]
        return (agent, { out in
            var out = out, data = out.data ?? [:]
            if case .object = data {} else { data = ["result": data] }
            data["routed_to"] = .string(pick)
            data["routing"] = routing
            out.data = data
            return out
        })
    }
}
