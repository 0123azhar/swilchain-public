// The exported capture and the questions it answers offline: why an event happened, what followed it, what it cost, what
// went wrong. Every query reads the events by id and link, never by array order, so a reordered timeline gives the same answers.
import Foundation

/// A capture's events and limits, as a versioned, safe-by-default JSON document.
public struct CaptureArtifact: Codable, Sendable, Equatable {
    /// The format this version writes and reads.
    public static let currentFormatVersion = 1

    /// The units of every number with a unit.
    public struct Units: Codable, Sendable, Equatable {
        /// `nanoseconds` (monotonic, since the capture began) for every `…Ns` field.
        public var time = "nanoseconds"
        /// `USD` for every `costUsd` field.
        public var cost = "USD"
        /// `tokens` for every `…Tokens` field.
        public var usage = "tokens"
    }

    /// Evidence the capture did not keep.
    public struct Dropped: Codable, Sendable, Equatable {
        /// Events past ``CaptureLimits/maxEvents``.
        public var events: Int
        /// Links past ``CaptureLimits/maxLinks``.
        public var links: Int
        /// Records that arrived after finalizing. An artifact is frozen before any can, so `finalize()` writes 0 here and a turn
        /// that was still running shows as unended; ``CaptureSession/late`` counts them.
        public var late: Int
        /// Dropped events of work outside any turn (a backend run with no agent).
        public var noTurn: Int
        /// Dropped events per retained turn. Events of a turn whose start was itself dropped count only in ``events``.
        public var byTurn: [TurnDrops]

        /// Events one turn lost.
        public struct TurnDrops: Codable, Sendable, Equatable {
            /// The turn's start event.
            public var turn: CaptureEventID
            /// Events dropped.
            public var events: Int
        }
    }

    /// The artifact's format.
    public var formatVersion: Int
    /// Units of the numeric fields.
    public var units: Units
    /// The caller's label for what was captured.
    public var scenario: String?
    /// True for a snapshot of a capture that is still recording.
    public var open: Bool
    /// The limits in effect.
    public var limits: CaptureLimits
    /// What was not kept.
    public var dropped: Dropped
    /// The events, in record order.
    public var events: [CaptureEvent]

    init(scenario: String?, open: Bool, limits: CaptureLimits, dropped: Dropped, events: [CaptureEvent]) {
        formatVersion = Self.currentFormatVersion
        units = Units()
        self.scenario = scenario
        self.open = open
        self.limits = limits
        self.dropped = dropped
        self.events = events
    }

    /// Why an artifact could not be read.
    public enum DecodingError: Error, Equatable, CustomStringConvertible {
        /// The artifact was written in a format this version does not read.
        case unsupportedFormat(found: Int, supported: Int)
        /// A JSON Lines artifact holds fewer or more event lines than its header announces.
        case truncated(expected: Int, found: Int)
        public var description: String {
            switch self {
            case .unsupportedFormat(let found, let supported): "capture format \(found) is not supported (this version reads \(supported))"
            case .truncated(let expected, let found): "capture holds \(found) of the \(expected) event lines its header announces"
            }
        }
    }

    /// The artifact as JSON, keys sorted.
    public func jsonData() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// The artifact as JSON Lines: a header with every field but the events and with `eventLines`, the number of event lines
    /// that follow, then one event per line.
    public func jsonl() throws -> String {
        struct Header: Encodable {
            var artifact: CaptureArtifact
            var eventLines: Int
            enum Key: String, CodingKey { case eventLines }
            func encode(to encoder: any Encoder) throws {
                try artifact.encode(to: encoder)
                var c = encoder.container(keyedBy: Key.self)
                try c.encode(eventLines, forKey: .eventLines)
            }
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var head = self
        head.events = []
        return String(decoding: try e.encode(Header(artifact: head, eventLines: events.count)), as: UTF8.self)
            + (try events.map { "\n" + String(decoding: try e.encode($0), as: UTF8.self) }).joined()
    }

    /// Reads an artifact written by ``jsonData()``. A newer format throws ``DecodingError/unsupportedFormat(found:supported:)``;
    /// kinds and relations this version does not know are kept and listed in ``unfamiliar``.
    public static func decode(_ data: Data) throws -> CaptureArtifact {
        struct Header: Decodable { var formatVersion: Int }
        let found = try JSONDecoder().decode(Header.self, from: data).formatVersion
        guard found == currentFormatVersion else { throw DecodingError.unsupportedFormat(found: found, supported: currentFormatVersion) }
        return try JSONDecoder().decode(CaptureArtifact.self, from: data)
    }

    /// Reads an artifact written by ``jsonl()``. A file with fewer or more event lines than its header announces throws
    /// ``DecodingError/truncated(expected:found:)``.
    public static func decode(jsonl: String) throws -> CaptureArtifact {
        struct Count: Decodable { var eventLines: Int? }
        let lines = jsonl.split(separator: "\n", omittingEmptySubsequences: true)
        guard let first = lines.first else { throw Swift.DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "empty capture")) }
        if let n = try JSONDecoder().decode(Count.self, from: Data(first.utf8)).eventLines, n != lines.count - 1 {
            throw DecodingError.truncated(expected: n, found: lines.count - 1)
        }
        var a = try decode(Data(first.utf8))
        a.events = try lines.dropFirst().map { try JSONDecoder().decode(CaptureEvent.self, from: Data($0.utf8)) }
        return a
    }

    /// Kinds and relations this version does not know, kept as they were read: `kind:<code>` and `relation:<code>`.
    public var unfamiliar: [String] {
        var out = Set<String>()
        for e in events {
            if !CaptureKind.known.contains(e.kind) { out.insert("kind:\(e.kind)") }
            for l in e.links where !CaptureRelation.known.contains(l.relation) { out.insert("relation:\(l.relation)") }
        }
        return out.sorted()
    }
}

// MARK: - Queries

/// The answer to "why did this happen?": the recorded causes of one event, never a model's reasoning.
public struct CaptureWhy: Sendable, Equatable, CustomStringConvertible {
    /// One step back along the primary cause.
    public struct Step: Sendable, Equatable {
        /// The cause.
        public var event: CaptureEventID
        /// Its kind.
        public var kind: CaptureKind
        /// How the previous event relates to it.
        public var via: CaptureRelation
    }

    /// How the chain ends.
    public enum End: Sendable, Equatable {
        /// At a legitimate root: a top-level turn or an uncalled backend run.
        case root(CaptureEventID)
        /// At a link whose target the capture never knew (the provider did not say).
        case unknown(CaptureRelation)
        /// At an event the capture dropped or never held.
        case evicted(CaptureEventID)
        /// At an event with no recorded cause that is not a root.
        case noCause(CaptureEventID)
        /// The subject is not in the capture.
        case missing
    }

    /// The event asked about.
    public var subject: CaptureEventID
    /// Its kind, nil when missing.
    public var kind: CaptureKind?
    /// Its immediate causes: every link it carries.
    public var causes: [CaptureLink]
    /// The primary causal chain, nearest first.
    public var chain: [Step]
    /// Every event reachable through any link, sorted.
    public var ancestry: [CaptureEventID]
    /// Links on the way whose target is unknown.
    public var unknownLinks: [CaptureRelation]
    /// How the chain ends.
    public var end: End

    /// `e12 tool.started ← enabledBy e11 tool.retry ← … ← e1 turn.started (root)`; ids, kinds and relations only.
    public var description: String {
        guard let kind else { return "\(subject): not in the capture" }
        var s = "\(subject) \(kind)"
        for step in chain { s += " ← \(step.via) \(step.event) \(step.kind)" }
        switch end {
        case .root: s += " (root)"
        case .unknown(let r): s += " ← \(r) unknown"
        case .evicted(let id): s += " ← \(id) (evicted)"
        case .noCause: s += " (no recorded cause)"
        case .missing: break
        }
        return s
    }
}

/// Time, executions, tokens and cost attributed to one event. A token count or cost is nil when unavailable; `partial` is
/// true when some of it is unavailable or the evidence is incomplete.
public struct CaptureCost: Sendable, Equatable, CustomStringConvertible {
    /// The event asked about.
    public var subject: CaptureEventID
    /// Monotonic nanoseconds from its start to its end, when both were recorded. Parallel work overlaps: never sum these.
    public var elapsedNs: UInt64?
    /// Entries into the tool body (a tool request or execution).
    public var executions: Int?
    /// Model responses counted, or backend runs whose reported usage is counted.
    public var responses: Int
    /// Input tokens, cached ones included.
    public var inputTokens: Int?
    /// Cached input tokens (part of input).
    public var cachedTokens: Int?
    /// Output tokens.
    public var outputTokens: Int?
    /// US dollars.
    public var costUsd: Double?
    /// Where the cost figures came from.
    public var costSources: [Usage.CostSource]
    /// Whether some figure is unavailable for part of the subject, or its evidence is incomplete.
    public var partial: Bool

    public var description: String {
        func n(_ v: Int?) -> String { v.map(String.init) ?? "unavailable" }
        var parts = ["\(subject)"]
        if let e = elapsedNs { parts.append("elapsed \(e) ns") }
        if let x = executions { parts.append("\(x) executions") }
        if responses > 0 || inputTokens != nil {
            parts.append("\(responses) responses, input \(n(inputTokens)) (cached \(n(cachedTokens))), output \(n(outputTokens)) tokens")
            parts.append("cost " + (costUsd.map { "\($0) USD" } ?? "unavailable") + (costSources.isEmpty ? "" : " (\(costSources.map(\.rawValue).joined(separator: ", ")))"))
        }
        if partial { parts.append("partial") }
        return parts.joined(separator: ", ")
    }
}

/// Counts over a whole capture.
public struct CaptureTotals: Sendable, Equatable {
    /// Turns started.
    public var turns = 0
    /// Model responses.
    public var modelResponses = 0
    /// Logical tool requests.
    public var toolRequests = 0
    /// Entries into tool bodies.
    public var toolExecutions = 0
    /// Tool retries the agent performed.
    public var toolRetries = 0
    /// Model retries the agent performed.
    public var modelRetries = 0
    /// Whole backend runs repeated.
    public var backendRetries = 0
    /// Model-facing tool results.
    public var toolResults = 0
}

/// Why a selector did not return exactly one event.
public enum CaptureQueryError: Error, Equatable, CustomStringConvertible {
    /// Nothing matched.
    case noMatch(CaptureKind)
    /// Several matched; select by structure (a response and a position), not by name.
    case ambiguous(Int)
    public var description: String {
        switch self {
        case .noMatch(let k): "no \(k) event matches"
        case .ambiguous(let n): "\(n) events match; select by structure (issuing response and position), not by name"
        }
    }
}

/// Whether a capture holds enough to support an absence, an upper bound or an exact count.
public struct CaptureEvidence: Sendable, Equatable {
    /// Why the evidence is insufficient: `open`, `noTurns` (no turn or standalone backend run), `unended`, `dropped`, `late`,
    /// `missing` (an event links to an event the artifact does not hold: it was removed or the file is corrupt). Empty when complete.
    public var gaps: [String]
    /// True when nothing is missing.
    public var isComplete: Bool { gaps.isEmpty }
}

extension CaptureArtifact {
    /// Events by id.
    var byId: [CaptureEventID: CaptureEvent] { Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    /// The event with `id`.
    public func event(_ id: CaptureEventID) -> CaptureEvent? { events.first { $0.id == id } }

    /// Events of `kind`, by id.
    public func events(_ kind: CaptureKind) -> [CaptureEvent] { events.filter { $0.kind == kind }.sorted { $0.id < $1.id } }

    /// The one event of `kind` that matches; throws ``CaptureQueryError`` for none or several.
    public func single(_ kind: CaptureKind, where match: (CaptureEvent) -> Bool = { _ in true }) throws -> CaptureEvent {
        let found = events(kind).filter(match)
        guard let first = found.first else { throw CaptureQueryError.noMatch(kind) }
        guard found.count == 1 else { throw CaptureQueryError.ambiguous(found.count) }
        return first
    }

    /// The request a response issued at `position`.
    public func toolRequest(issuedBy response: CaptureEventID, position: Int) throws -> CaptureEvent {
        try single(.toolRequested) { $0.links.contains { $0.relation == .issuedBy && $0.target == response && $0.position == position } }
    }

    /// The request for tool `name`; ``CaptureQueryError/ambiguous(_:)`` when the name was requested more than once.
    public func toolRequest(named name: String) throws -> CaptureEvent { try single(.toolRequested) { $0.name == name } }

    /// Entries into the tool body for a request, by attempt.
    public func executions(of request: CaptureEventID) -> [CaptureEvent] {
        events(.toolStarted).filter { $0.link(.attemptOf)?.target == request }.sorted { ($0.attempt ?? 0, $0.id) < ($1.attempt ?? 0, $1.id) }
    }

    /// The model-facing result of a request.
    public func result(of request: CaptureEventID) -> CaptureEvent? {
        events(.toolResult).first { $0.link(.about)?.target == request }
    }

    /// Model attempts that delivered `result` unchanged.
    public func consumers(of result: CaptureEventID) -> [CaptureEventID] {
        events(.modelRequested).filter { $0.links.contains { $0.relation == .consumes && $0.target == result && $0.disposition == nil } }.map(\.id)
    }

    /// The order of preference among an event's links when following its primary cause.
    static let primary: [CaptureRelation] = [.enabledBy, .decidedAfter, .endOf, .producedBy, .transforms, .attemptOf, .about, .issuedBy,
                                             .respondsTo, .calledBy, .partOf]

    /// Why `id` happened: its immediate causes, the primary chain back to a root or an unknown, and its full ancestry.
    public func why(_ id: CaptureEventID) -> CaptureWhy {
        let index = byId
        guard let subject = index[id] else {
            return CaptureWhy(subject: id, kind: nil, causes: [], chain: [], ancestry: [], unknownLinks: [], end: .missing)
        }
        var chain: [CaptureWhy.Step] = [], seen: Set<CaptureEventID> = [id], unknown: [CaptureRelation] = []
        var current = subject, end = CaptureWhy.End.noCause(id)
        while true {
            if current.root == true { end = .root(current.id); break }
            let pick = Self.primary.lazy.compactMap { r in current.links.first { $0.relation == r && ($0.relation != .consumes || $0.disposition == nil) } }.first
            guard let link = pick else { end = .noCause(current.id); break }
            guard let target = link.target else { end = .unknown(link.relation); break }
            guard let next = index[target] else { end = .evicted(target); break }
            guard seen.insert(target).inserted else { end = .noCause(current.id); break }
            chain.append(.init(event: target, kind: next.kind, via: link.relation))
            current = next
        }
        var ancestry: Set<CaptureEventID> = [], queue = [subject]
        while let e = queue.popLast() {
            for l in e.links where l.relation != .consumes || l.disposition == nil {
                guard let t = l.target else { unknown.append(l.relation); continue }
                if ancestry.insert(t).inserted, let next = index[t] { queue.append(next) }
            }
        }
        return CaptureWhy(subject: id, kind: subject.kind, causes: subject.links, chain: chain, ancestry: ancestry.sorted(),
                          unknownLinks: unknown, end: end)
    }

    /// Events that `id` led to: everything reachable forward through causal links (enclosure excluded), sorted.
    public func successors(of id: CaptureEventID) -> [CaptureEventID] {
        var forward: [CaptureEventID: [CaptureEventID]] = [:]
        for e in events {
            for l in e.links where l.relation != .partOf && l.relation != .providerCall && (l.relation != .consumes || l.disposition == nil) {
                if let t = l.target { forward[t, default: []].append(e.id) }
            }
        }
        var out: Set<CaptureEventID> = [], queue = [id]
        while let e = queue.popLast() {
            for n in forward[e] ?? [] where out.insert(n).inserted { queue.append(n) }
        }
        return out.sorted()
    }

    /// Counts over the whole capture.
    public var totals: CaptureTotals {
        var t = CaptureTotals()
        for e in events {
            switch e.kind {
            case .turnStarted: t.turns += 1
            case .modelResponded: t.modelResponses += 1
            case .toolRequested: t.toolRequests += 1
            case .toolStarted: t.toolExecutions += 1
            case .toolRetry where e.effective == .retry: t.toolRetries += 1
            case .modelRetry where e.effective == .retry: t.modelRetries += 1
            case .backendRetry where e.effective == .retry: t.backendRetries += 1
            case .toolResult: t.toolResults += 1
            default: break
            }
        }
        return t
    }

    /// Whether the capture can support an absence, an upper bound or an exact count, for one unit or for all of them. A unit is
    /// a turn or a standalone backend run (a root backend attempt); `turn` selects one by its start event.
    public func evidence(turn: CaptureEventID? = nil) -> CaptureEvidence {
        var gaps: [String] = []
        if open { gaps.append("open") }
        let turns = events(.turnStarted).filter { turn == nil || $0.id == turn }
        let runs = events(.backendStarted).filter { $0.root == true && $0.turn == nil && (turn == nil || $0.id == turn) }
        if turns.isEmpty && runs.isEmpty { gaps.append("noTurns") }
        let ended = Set(events(.turnEnded).compactMap { $0.link(.endOf)?.target })
        if turns.contains(where: { !ended.contains($0.id) }) || runs.contains(where: { !backendRunEnded($0.id) }) { gaps.append("unended") }
        let lost = dropped.byTurn.filter { d in turn == nil || d.turn == turn }.reduce(0) { $0 + $1.events }
        // Drops outside every turn may belong to the selected run; drops of unretained turns cannot belong to a retained unit.
        let outside = turn == nil ? dropped.events : (runs.isEmpty ? 0 : dropped.noTurn)
        if lost > 0 || outside > 0 || dropped.links > 0 { gaps.append("dropped") }
        if dropped.late > 0 { gaps.append("late") }
        let scope = turn.map(members) ?? Set(events.map(\.id))
        if !danglingLinks.filter({ scope.contains($0) }).isEmpty { gaps.append("missing") }
        return CaptureEvidence(gaps: gaps)
    }

    /// Events that link to an event the artifact does not hold. The recorder never writes such a link, so each one means an
    /// event was removed after the capture.
    var danglingLinks: [CaptureEventID] {
        let ids = Set(events.map(\.id))
        return events.filter { $0.links.contains { $0.target.map { !ids.contains($0) } ?? false } }.map(\.id).sorted()
    }

    /// The events of one unit: for a turn, the events recorded in it; for a standalone backend run, every event linked back
    /// to its first attempt.
    func members(of unit: CaptureEventID) -> Set<CaptureEventID> {
        guard let root = event(unit) else { return [] }
        if root.kind == .turnStarted { return Set(events.filter { $0.id == unit || $0.turn == unit }.map(\.id)) }
        var forward: [CaptureEventID: [CaptureEventID]] = [:]
        for e in events { for l in e.links { if let t = l.target { forward[t, default: []].append(e.id) } } }
        var out: Set<CaptureEventID> = [unit], queue = [unit]
        while let e = queue.popLast() { for n in forward[e] ?? [] where out.insert(n).inserted { queue.append(n) } }
        return out
    }

    /// Whether a backend run that started at `root` finished: every attempt ended, and every decision to repeat it led to
    /// another attempt or a cancellation.
    func backendRunEnded(_ root: CaptureEventID) -> Bool {
        var attempt: CaptureEventID? = root
        while let start = attempt {
            guard let ended = events(.backendEnded).first(where: { $0.link(.endOf)?.target == start }) else { return false }
            guard let decision = events(.backendRetry).first(where: { $0.link(.decidedAfter)?.target == ended.id }), decision.effective == .retry else { return true }
            if events(.backendCancelled).contains(where: { $0.link(.decidedAfter)?.target == decision.id }) { return true }
            attempt = events(.backendStarted).first { $0.link(.enabledBy)?.target == decision.id }?.id
        }
        return false
    }

    /// What `id` cost. For a turn: its own model responses, or its backend run's reported total (nested turns only with
    /// `includingNested`), and its elapsed time. A model call that broke off, and a backend run that ended without a total, report no
    /// tokens: the turn is then `partial`, and its counts are nil when nothing else was reported.
    /// For a response or model attempt: that response's usage. For a tool request: its executions and the time to its result.
    /// For an execution: its own time.
    public func cost(_ id: CaptureEventID, includingNested: Bool = false) -> CaptureCost {
        var c = CaptureCost(subject: id, elapsedNs: nil, executions: nil, responses: 0, inputTokens: nil, cachedTokens: nil, outputTokens: nil,
                            costUsd: nil, costSources: [], partial: false)
        guard let e = event(id) else { c.partial = true; return c }
        func end(_ start: CaptureEventID, _ kind: CaptureKind) -> CaptureEvent? { events(kind).first { $0.link(.endOf)?.target == start } }
        var responses: [CaptureEvent] = []
        switch e.kind {
        case .turnStarted:
            var turns: Set<CaptureEventID> = [id]
            if includingNested {
                var grew = true
                while grew {
                    grew = false
                    for t in events(.turnStarted) where !turns.contains(t.id) {
                        if let parent = t.link(.calledBy)?.target, let p = event(parent), let pt = p.turn, turns.contains(pt) { turns.insert(t.id); grew = true }
                    }
                }
            }
            responses = events(.modelResponded).filter { $0.turn.map(turns.contains) ?? false }
            // A backend turn's total is reported once, on its end; its attempts' own usage is part of that total.
            responses += events(.turnEnded).filter { $0.usage != nil && $0.link(.endOf)?.target.map(turns.contains) == true }
            if let ended = end(id, .turnEnded) { c.elapsedNs = ended.atNs &- e.atNs } else { c.partial = true }
            if !evidence(turn: id).gaps.filter({ $0 != "open" }).isEmpty { c.partial = true }
            if missesUsage(in: turns, delegated: includingNested) { c.partial = true }
            else if responses.isEmpty { c.inputTokens = 0; c.cachedTokens = 0; c.outputTokens = 0; c.costUsd = 0 }
        case .modelResponded: responses = [e]
        case .modelRequested:
            responses = events(.modelResponded).filter { $0.link(.respondsTo)?.target == id }
            if let r = responses.first { c.elapsedNs = r.atNs &- e.atNs } else { c.partial = true }
        case .toolRequested:
            c.executions = executions(of: id).count
            if let r = result(of: id) { c.elapsedNs = r.atNs &- e.atNs }
        case .toolStarted:
            c.executions = 1
            c.elapsedNs = end(id, .toolEnded)?.durationNs
        case .backendStarted:
            let ended = end(id, .backendEnded)
            c.elapsedNs = ended?.durationNs
            if let u = ended?.usage { c.responses = 1; add(u, to: &c, first: true) } else { c.partial = true }
            return c
        default:
            if let d = e.durationNs { c.elapsedNs = d }
        }
        if !responses.isEmpty {
            c.responses = responses.count
            var first = true
            for r in responses.sorted(by: { $0.id < $1.id }) {
                add(r.usage ?? CaptureUsage(), to: &c, first: first)
                first = false
            }
        }
        return c
    }

    /// Whether some work in these turns may have cost tokens that no event reports: a model call without a response, a backend run
    /// without a total, an attempt of one without counts or, for a cost that counts `delegated` work, another agent that recorded nothing.
    func missesUsage(in turns: Set<CaptureEventID>, delegated: Bool) -> Bool {
        let answered = Set(events(.modelResponded).compactMap { $0.link(.respondsTo)?.target })
        let metered = Set(events(.turnEnded).filter { $0.usage != nil }.compactMap { $0.link(.endOf)?.target })
        let recorded = Set(events(.turnStarted).compactMap { $0.link(.calledBy)?.target })
        return events.contains { e in
            guard let turn = e.turn, turns.contains(turn) else { return false }
            switch e.kind {
            case .modelRequested: return !answered.contains(e.id)
            case .opaqueBoundary: return !metered.contains(turn)
            case .backendEnded: return e.usage?.inputTokens == nil || e.usage?.outputTokens == nil   // the run's total leaves the attempt out
            case .toolStarted: return delegated && e.delegates == true && !recorded.contains(e.id)
            default: return false
            }
        }
    }

    /// Adds one response's usage: a count unavailable in some responses but not others makes the total partial.
    func add(_ u: CaptureUsage, to c: inout CaptureCost, first: Bool) {
        func sum(_ total: inout Int?, _ v: Int?) {
            if first { total = v; return }
            if (total == nil) != (v == nil) { c.partial = true }
            if let v { total = (total ?? 0) + v }
        }
        sum(&c.inputTokens, u.inputTokens)
        sum(&c.cachedTokens, u.cachedTokens)
        sum(&c.outputTokens, u.outputTokens)
        if first { c.costUsd = u.costUsd } else {
            if (c.costUsd == nil) != (u.costUsd == nil) { c.partial = true }
            if let v = u.costUsd { c.costUsd = (c.costUsd ?? 0) + v }
        }
        if let s = u.costSource, !c.costSources.contains(s) { c.costSources.append(s); c.costSources.sort { $0.rawValue < $1.rawValue } }
        if u.inputTokens == nil || u.outputTokens == nil { c.partial = true }
    }
}

// MARK: - Findings

/// A problem a capture shows, with a stable code, the event it concerns and only safe evidence.
public struct CaptureFinding: Codable, Sendable, Equatable, CustomStringConvertible {
    /// A finding's stable code.
    public struct Code: CaptureCodeValue {
        public let rawValue: String
        /// Creates a code.
        public init(rawValue: String) { self.rawValue = rawValue }
        /// A tool request's model-facing result is a failure.
        public static let toolFailed = Code(rawValue: "TOOL_FAILED")
        /// A retry was declined because the request used its attempts.
        public static let toolRetryExhausted = Code(rawValue: "TOOL_RETRY_EXHAUSTED")
        /// A call-stage guardrail blocked or substituted a request; the tool did not run.
        public static let toolBlocked = Code(rawValue: "TOOL_BLOCKED")
        /// A result-stage guardrail rewrote or blocked a result after the tool ran.
        public static let toolResultWithheld = Code(rawValue: "TOOL_RESULT_WITHHELD")
        /// A provider omitted the id or the issuing response of a call.
        public static let providerLinkUnknown = Code(rawValue: "PROVIDER_LINK_UNKNOWN")
        /// Two requests carried the same provider id; they remain separate requests.
        public static let providerIdReused = Code(rawValue: "PROVIDER_ID_REUSED")
        /// Work ran behind a boundary the capture cannot see into.
        public static let opaqueBoundary = Code(rawValue: "OPAQUE_BOUNDARY")
        /// The capture dropped evidence, received late records, holds a turn that never ended, or links to an event it does not hold.
        public static let captureIncomplete = Code(rawValue: "CAPTURE_INCOMPLETE")
    }

    /// How serious a finding is.
    public struct Severity: CaptureCodeValue {
        public let rawValue: String
        /// Creates a severity.
        public init(rawValue: String) { self.rawValue = rawValue }
        /// Expected or informative.
        public static let info = Severity(rawValue: "info")
        /// Likely to change an answer.
        public static let warn = Severity(rawValue: "warn")
        /// A failure.
        public static let error = Severity(rawValue: "error")
    }

    /// One entry of the catalogue.
    public struct Definition: Sendable, Equatable {
        /// The code.
        public var code: Code
        /// The severity.
        public var severity: Severity
        /// The area: `tool`, `provider`, `boundary` or `capture`.
        public var kind: String
        /// When the finding is raised.
        public var trigger: String
        /// What to do about it.
        public var remediation: String
    }

    /// Every finding this version raises.
    public static let catalogue: [Definition] = [
        Definition(code: .toolFailed, severity: .warn, kind: "tool", trigger: "a request's model-facing result is a failure",
                   remediation: "inspect the tool, or allow a retry with ToolRetryPolicy"),
        Definition(code: .toolRetryExhausted, severity: .warn, kind: "tool", trigger: "a retry was declined with reason budgetExhausted",
                   remediation: "raise the budget or fix the condition"),
        Definition(code: .toolBlocked, severity: .info, kind: "tool", trigger: "a call-stage guardrail blocked or substituted a request",
                   remediation: "check the guardrail"),
        Definition(code: .toolResultWithheld, severity: .info, kind: "tool", trigger: "a result-stage guardrail rewrote or blocked a result after execution",
                   remediation: "check the guardrail"),
        Definition(code: .providerLinkUnknown, severity: .info, kind: "provider", trigger: "a provider omitted a call's id or issuing response",
                   remediation: "expected at an opaque provider"),
        Definition(code: .providerIdReused, severity: .info, kind: "provider", trigger: "two requests carried the same provider id",
                   remediation: "none needed; requests stay separate occurrences"),
        Definition(code: .opaqueBoundary, severity: .info, kind: "boundary", trigger: "work ran behind a backend, remote agent or uninstrumented agent",
                   remediation: "capture inside the boundary, if it supports capture"),
        Definition(code: .captureIncomplete, severity: .warn, kind: "capture", trigger: "dropped events or links, late records, a turn that never ended, or a link to a missing event",
                   remediation: "raise CaptureLimits, or finalize after the work ends"),
    ]

    /// The code.
    public var code: Code
    /// The severity.
    public var severity: Severity
    /// The area.
    public var kind: String
    /// The event it concerns.
    public var subject: CaptureEventID?
    /// The enclosing turn.
    public var turn: CaptureEventID?
    /// The enclosing turn's agent (an alias unless declared safe).
    public var agent: String?
    /// Safe evidence: ids, counts and codes.
    public var evidence: [String: String]
    /// What to do about it.
    public var remediation: String

    public var description: String {
        "\(code) (\(severity)) at \(subject.map(\.description) ?? "capture")" + (evidence.isEmpty ? "" : ": "
            + evidence.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
    }
}

extension CaptureArtifact {
    /// The findings the events show, ordered by subject and code. A recovered failure is timeline data, not a finding.
    public var findings: [CaptureFinding] {
        let index = byId
        func make(_ code: CaptureFinding.Code, _ subject: CaptureEventID?, turn: CaptureEventID?, _ evidence: [String: String]) -> CaptureFinding {
            let d = CaptureFinding.catalogue.first { $0.code == code }!
            return CaptureFinding(code: code, severity: d.severity, kind: d.kind, subject: subject, turn: turn,
                                  agent: turn.flatMap { index[$0]?.name }, evidence: evidence, remediation: d.remediation)
        }
        var out: [CaptureFinding] = []
        var ids: [String: [CaptureEventID]] = [:]
        for e in events {
            switch e.kind {
            case .toolResult:
                let request = e.link(.about)?.target
                let n = request.map { executions(of: $0).count } ?? 0
                if e.outcome == .failed {
                    out.append(make(.toolFailed, e.id, turn: e.turn, ["request": request.map(\.description) ?? "unknown", "executions": "\(n)",
                                                                       "reason": e.reason?.rawValue ?? CaptureCode.failed.rawValue]))
                }
                if e.disposition == .withheld {
                    out.append(make(.toolResultWithheld, e.id, turn: e.turn, ["guardrail": e.guardrail ?? "unknown", "executions": "\(n)",
                                                                               "verdict": e.verdict?.rawValue ?? ""]))
                }
            case .toolRetry where e.effective == .decline && e.reason == ToolRetryDecision.Reason.budgetExhausted.code:
                out.append(make(.toolRetryExhausted, e.id, turn: e.turn, ["attempt": e.attempt.map(String.init) ?? "?",
                                                                           "budget": e.budget.map(String.init) ?? "?", "source": e.source ?? "unknown"]))
            case .toolBlocked:
                let n = e.link(.about)?.target.map { executions(of: $0).count } ?? 0
                out.append(make(.toolBlocked, e.id, turn: e.turn, ["stage": e.stage?.rawValue ?? "", "guardrail": e.guardrail ?? "unknown",
                                                                    "verdict": e.verdict?.rawValue ?? "", "executions": "\(n)"]))
            case .toolRequested:
                if e.providerId == CaptureCode.unknown.rawValue {
                    out.append(make(.providerLinkUnknown, e.id, turn: e.turn, ["missing": "providerId"]))
                } else if let p = e.providerId { ids[p, default: []].append(e.id) }
                if e.links.contains(where: { $0.target == nil }) {
                    out.append(make(.providerLinkUnknown, e.id, turn: e.turn, ["missing": e.links.filter { $0.target == nil }.map(\.relation.rawValue).joined(separator: ",")]))
                }
            case .providerToolStarted where e.links.contains { $0.target == nil }:
                out.append(make(.providerLinkUnknown, e.id, turn: e.turn, ["missing": e.links.filter { $0.target == nil }.map(\.relation.rawValue).joined(separator: ",")]))
            case .opaqueBoundary:
                out.append(make(.opaqueBoundary, e.id, turn: e.turn, ["boundary": e.reason?.rawValue ?? "unknown"]))
            case .toolStarted where e.delegates == true && !events.contains { $0.kind == .turnStarted && $0.link(.calledBy)?.target == e.id }:
                out.append(make(.opaqueBoundary, e.id, turn: e.turn, ["boundary": "agent"]))
            default: break
            }
        }
        for (id, reqs) in ids where reqs.count > 1 {
            let first = reqs.min()!
            out.append(make(.providerIdReused, first, turn: index[first]?.turn, ["providerId": id, "requests": reqs.sorted().map(\.description).joined(separator: ",")]))
        }
        let ended = Set(events(.turnEnded).compactMap { $0.link(.endOf)?.target })
        for t in events(.turnStarted) {
            let lost = dropped.byTurn.first { $0.turn == t.id }?.events ?? 0
            if lost > 0 { out.append(make(.captureIncomplete, t.id, turn: t.id, ["dropped": "\(lost)"])) }
            else if !open, !ended.contains(t.id) { out.append(make(.captureIncomplete, t.id, turn: t.id, ["unended": "true"])) }
        }
        let unattributed = dropped.events - dropped.byTurn.reduce(0) { $0 + $1.events }   // outside any turn, or in unretained turns
        if unattributed > 0 || dropped.links > 0 || dropped.late > 0 {
            out.append(make(.captureIncomplete, nil, turn: nil, ["dropped": "\(unattributed)", "droppedLinks": "\(dropped.links)", "late": "\(dropped.late)"]))
        }
        for id in danglingLinks {                                   // an event removed from the artifact after the capture
            let e = index[id]!
            out.append(make(.captureIncomplete, id, turn: e.turn, ["missing": e.links.compactMap(\.target).filter { index[$0] == nil }.map(\.description).joined(separator: ",")]))
        }
        return out.sorted { ($0.subject?.rawValue ?? 0, $0.code.rawValue) < ($1.subject?.rawValue ?? 0, $1.code.rawValue) }
    }
}

extension ToolRetryDecision.Reason {
    /// The reason as a capture code.
    var code: CaptureCode { CaptureCode(rawValue: rawValue) }
}
