// Expectations over a saved capture, for a regression test in any test framework: each check throws CaptureExpectationFailed
// with the constraint, the observation, the events involved and the causal path. A check never passes for lack of evidence:
// an absence or an upper bound over dropped, late, open or unended evidence fails as insufficient evidence, and the context
// refuses an empty capture, another scenario's capture, or a request outside the turn under test.
import Foundation

/// Why a capture expectation did not hold. Its description names the constraint, what was observed, the events involved and
/// the causal path; every part is an id, a kind, a code or a count, so it is as safe to print as the artifact.
public struct CaptureExpectationFailed: Error, Sendable, Equatable, CustomStringConvertible {
    /// How the expectation failed.
    public struct Reason: CaptureCodeValue {
        public let rawValue: String
        /// Creates a reason from its stable code.
        public init(rawValue: String) { self.rawValue = rawValue }
        /// The evidence contradicts the expectation.
        public static let violated = Reason(rawValue: "violated")
        /// The expectation needs evidence the capture does not hold (dropped, late, open, unended or missing).
        public static let insufficientEvidence = Reason(rawValue: "insufficientEvidence")
        /// The expectation does not apply to this capture: another scenario, no turn, or a selection that matched none or several.
        public static let notApplicable = Reason(rawValue: "notApplicable")
    }

    /// How it failed.
    public var reason: Reason
    /// The constraint, such as `executions of e4 == 2`.
    public var expectation: String
    /// What the capture shows, such as `1 execution`.
    public var observed: String
    /// The observed count, when the expectation counts.
    public var observedCount: Int?
    /// The events involved, sorted.
    public var events: [CaptureEventID]
    /// The causal path of the subject, when there is one.
    public var path: CaptureWhy?
    /// Why the evidence is insufficient (``CaptureEvidence/gaps``); empty otherwise.
    public var gaps: [String]

    /// Describes a failed expectation.
    public init(reason: Reason, expectation: String, observed: String, observedCount: Int? = nil, events: [CaptureEventID] = [],
                path: CaptureWhy? = nil, gaps: [String] = []) {
        self.reason = reason
        self.expectation = expectation
        self.observed = observed
        self.observedCount = observedCount
        self.events = events.sorted()
        self.path = path
        self.gaps = gaps
    }

    public var description: String {
        let head: String = switch reason {
        case .insufficientEvidence: "insufficient evidence for"
        case .notApplicable: "expectation not applicable"
        default: "expectation violated"
        }
        var lines = ["\(head): \(expectation)", "  observed: \(observed)" + (events.isEmpty ? "" : " [\(events.map(\.description).joined(separator: ", "))]")]
        if !gaps.isEmpty { lines.append("  evidence gaps: \(gaps.joined(separator: ", "))") }
        if let path { lines.append("  path: \(path)") }
        return lines.joined(separator: "\n")
    }
}

/// Expectations about one turn of a finished capture, for a regression test.
///
/// ```swift
/// let saved = try CaptureArtifact.decode(Data(contentsOf: url))
/// let expect = try CaptureExpectations(saved, scenario: "build-log")
/// let a = try expect.toolRequest(step: 1, position: 0)
/// try expect.executions(of: a, 2)
/// try expect.retryBudget(of: a, maxAttempts: 2)     // the first attempt counts: one retry
/// try expect.result(of: a, .ok)
/// try expect.noFinding(.toolFailed)
/// ```
///
/// Each check throws ``CaptureExpectationFailed``. An absence or an upper bound (``noFinding(_:)``, ``executions(of:_:)``,
/// ``blocked(_:)``, ``retryBudget(of:maxAttempts:)``) holds only over complete evidence; otherwise it fails with
/// ``CaptureExpectationFailed/Reason/insufficientEvidence``. A presence (``finding(_:)``, ``result(of:_:)``) holds as soon as
/// the evidence shows it.
public struct CaptureExpectations: Sendable {
    /// The capture.
    public let artifact: CaptureArtifact
    /// The start event of the turn under test (or of a standalone backend run).
    public let turn: CaptureEventID
    /// The turn and the agent turns nested in it.
    public let turns: Set<CaptureEventID>

    /// Expectations about `turn` of a capture labelled `scenario`. Without `turn`, the capture must hold exactly one top-level
    /// turn or standalone backend run. Throws ``CaptureExpectationFailed`` for another scenario, an empty capture or an unknown turn.
    public init(_ artifact: CaptureArtifact, scenario: String, turn: CaptureEventID? = nil) throws {
        guard artifact.scenario == scenario else {
            throw CaptureExpectationFailed(reason: .notApplicable, expectation: "a capture of scenario \(scenario)",
                                           observed: artifact.scenario.map { "scenario \($0)" } ?? "no scenario")
        }
        let units = artifact.events.filter { ($0.kind == .turnStarted || ($0.kind == .backendStarted && $0.turn == nil)) && $0.root == true }
        let unit: CaptureEventID
        if let turn {
            guard let e = artifact.event(turn), e.kind == .turnStarted || (e.kind == .backendStarted && e.root == true) else {
                throw CaptureExpectationFailed(reason: .notApplicable, expectation: "turn \(turn) in the capture", observed: "no such turn",
                                               events: units.map(\.id))
            }
            unit = e.id
        } else {
            guard units.count == 1 else {
                throw CaptureExpectationFailed(reason: units.isEmpty ? .insufficientEvidence : .notApplicable,
                                               expectation: "exactly one top-level turn", observed: "\(units.count) top-level turns",
                                               observedCount: units.count, events: units.map(\.id),
                                               gaps: units.isEmpty ? artifact.evidence().gaps : [])
            }
            unit = units[0].id
        }
        var turns: Set<CaptureEventID> = [unit], grew = true
        while grew {
            grew = false
            for t in artifact.events(.turnStarted) where !turns.contains(t.id) {
                if let by = t.link(.calledBy)?.target, let caller = artifact.event(by), let ct = caller.turn, turns.contains(ct) {
                    turns.insert(t.id)
                    grew = true
                }
            }
        }
        self.artifact = artifact
        self.turn = unit
        self.turns = turns
    }

    /// Why the evidence for this turn and its nested turns is incomplete; empty when complete.
    public var gaps: [String] {
        var out: [String] = []
        for t in turns.sorted() { for g in artifact.evidence(turn: t).gaps where !out.contains(g) { out.append(g) } }
        return out
    }

    // MARK: Selection

    /// The tool request at `position` of the turn's model step `step`, whether the provider issued it or a middleware
    /// transformed the response. Selection is by structure, never by tool name.
    public func toolRequest(step: Int, position: Int) throws -> CaptureEvent {
        let responses = artifact.events(.modelResponded).filter { $0.turn == turn && $0.step == step }.map(\.id)
        var issuers = Set(responses), grew = true
        while grew {                                   // the response and each transformation of it, in turn
            grew = false
            for t in artifact.events(.completionTransformed) where !issuers.contains(t.id) && t.link(.transforms)?.target.map(issuers.contains) == true {
                issuers.insert(t.id)
                grew = true
            }
        }
        let found = artifact.events(.toolRequested).filter { $0.turn == turn && $0.position == position && $0.link(.issuedBy)?.target.map(issuers.contains) == true }
        guard found.count == 1 else {
            let gaps = found.isEmpty ? self.gaps : []
            throw CaptureExpectationFailed(reason: gaps.isEmpty ? .notApplicable : .insufficientEvidence,
                                           expectation: "one tool request at step \(step), position \(position) of \(turn)",
                                           observed: "\(found.count) requests", observedCount: found.count, events: found.map(\.id) + responses, gaps: gaps)
        }
        return found[0]
    }

    // MARK: Findings

    /// Findings that concern this turn or its nested turns (for a standalone backend run, the events linked to it), and
    /// capture-wide ones.
    public var findings: [CaptureFinding] {
        let run = artifact.event(turn)?.kind == .backendStarted ? artifact.members(of: turn) : []
        return artifact.findings.filter { f in f.turn.map(turns.contains) ?? (f.subject.map(run.contains) ?? true) }
    }

    /// No finding with `code`. Holds only over complete evidence.
    public func noFinding(_ code: CaptureFinding.Code) throws {
        let found = findings.filter { $0.code == code }
        if !found.isEmpty {
            throw CaptureExpectationFailed(reason: .violated, expectation: "no \(code) finding in \(turn)", observed: found.map(\.description).joined(separator: "; "),
                                           observedCount: found.count, events: found.compactMap(\.subject), path: found.first?.subject.map(artifact.why))
        }
        try complete("no \(code) finding in \(turn)", observed: "0 findings", count: 0)
    }

    /// At least one finding with `code`.
    public func finding(_ code: CaptureFinding.Code) throws {
        guard findings.contains(where: { $0.code == code }) else {
            let gaps = self.gaps
            throw CaptureExpectationFailed(reason: gaps.isEmpty ? .violated : .insufficientEvidence, expectation: "a \(code) finding in \(turn)",
                                           observed: "codes \(Set(findings.map(\.code.rawValue)).sorted())", observedCount: 0, gaps: gaps)
        }
    }

    // MARK: Requests

    /// Exactly `count` entries into the tool body for `request`. Fewer or as many over incomplete evidence is insufficient evidence.
    public func executions(of request: CaptureEvent, _ count: Int) throws {
        try own(request)
        let runs = artifact.executions(of: request.id), expectation = "executions of request \(request.id) == \(count)"
        let observed = "\(runs.count) execution\(runs.count == 1 ? "" : "s")"
        if runs.count > count {
            throw CaptureExpectationFailed(reason: .violated, expectation: expectation, observed: observed, observedCount: runs.count,
                                           events: runs.map(\.id), path: artifact.why(runs.last!.id))
        }
        let gaps = self.gaps
        if !gaps.isEmpty || runs.count < count {
            throw CaptureExpectationFailed(reason: gaps.isEmpty ? .violated : .insufficientEvidence, expectation: expectation, observed: observed,
                                           observedCount: runs.count, events: runs.map(\.id), path: artifact.why((runs.last ?? request).id), gaps: gaps)
        }
    }

    /// A call-stage guardrail blocked `request` and the tool body never ran.
    public func blocked(_ request: CaptureEvent) throws {
        try own(request)
        let blocks = artifact.events(.toolBlocked).filter { $0.link(.about)?.target == request.id }
        let runs = artifact.executions(of: request.id)
        guard !blocks.isEmpty, runs.isEmpty else {
            let gaps = runs.isEmpty ? self.gaps : []   // an execution contradicts the block; a missing block may have been lost
            throw CaptureExpectationFailed(reason: gaps.isEmpty ? .violated : .insufficientEvidence, expectation: "request \(request.id) blocked with 0 executions",
                                           observed: "\(blocks.count) blocks, \(runs.count) executions", observedCount: runs.count,
                                           events: blocks.map(\.id) + runs.map(\.id), path: artifact.why((runs.last ?? request).id), gaps: gaps)
        }
        try complete("request \(request.id) blocked with 0 executions", observed: "0 executions", count: 0, events: blocks.map(\.id))
    }

    /// `request` ran at most `maxAttempts` times, the first attempt included (so 2 permits one retry), and every retry decision
    /// about it applied that budget.
    public func retryBudget(of request: CaptureEvent, maxAttempts: Int) throws {
        try own(request)
        let runs = artifact.executions(of: request.id)
        let decisions = artifact.events(.toolRetry).filter { $0.link(.about)?.target == request.id }
        let allowed = max(0, maxAttempts - 1)
        let expectation = "request \(request.id) within a budget of \(maxAttempts) attempts (\(allowed) \(allowed == 1 ? "retry" : "retries"))"
        let retries = decisions.filter { $0.effective == .retry }.count
        let wrongBudget = decisions.filter { $0.budget != nil && $0.budget != maxAttempts }
        if runs.count > maxAttempts || !wrongBudget.isEmpty {
            throw CaptureExpectationFailed(reason: .violated, expectation: expectation,
                                           observed: "\(runs.count) attempts, \(retries) retries" + (wrongBudget.isEmpty ? "" : ", decided under budget \(wrongBudget.compactMap(\.budget).map(String.init).joined(separator: ","))"),
                                           observedCount: runs.count, events: runs.map(\.id) + decisions.map(\.id), path: artifact.why((runs.last ?? request).id))
        }
        try complete(expectation, observed: "\(runs.count) attempts, \(retries) retries", count: runs.count, events: runs.map(\.id) + decisions.map(\.id))
    }

    /// The model-facing result of `request` has `outcome` (`ok`, `failed`, `blocked`, `withheld`).
    public func result(of request: CaptureEvent, _ outcome: CaptureCode) throws {
        try own(request)
        let result = artifact.result(of: request.id)
        guard let result, result.outcome == outcome else {
            let gaps = result == nil ? self.gaps : []
            throw CaptureExpectationFailed(reason: gaps.isEmpty ? .violated : .insufficientEvidence, expectation: "result of request \(request.id) is \(outcome)",
                                           observed: result.map { "\($0.outcome?.rawValue ?? "none")" + ($0.reason.map { " (\($0))" } ?? "") } ?? "no result",
                                           events: [request.id] + (result.map { [$0.id] } ?? []) + artifact.executions(of: request.id).map(\.id),
                                           path: artifact.why((result ?? request).id), gaps: gaps)
        }
    }

    // MARK: Support

    /// Fails unless `request` is a tool request of this turn.
    func own(_ request: CaptureEvent) throws {
        guard request.kind == .toolRequested, let t = request.turn, turns.contains(t), artifact.event(request.id) == request else {
            throw CaptureExpectationFailed(reason: .notApplicable, expectation: "a tool request of \(turn)",
                                           observed: "\(request.kind) in \(request.turn.map(\.description) ?? "no turn")", events: [request.id])
        }
    }

    /// Fails as insufficient evidence unless the turn's evidence is complete.
    func complete(_ expectation: String, observed: String, count: Int, events: [CaptureEventID] = []) throws {
        let gaps = self.gaps
        guard gaps.isEmpty else {
            throw CaptureExpectationFailed(reason: .insufficientEvidence, expectation: expectation, observed: observed, observedCount: count,
                                           events: events, gaps: gaps)
        }
    }
}
