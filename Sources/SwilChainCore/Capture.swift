// Run capture: an opt-in, bounded record of what one or more agent turns did, with typed causal links between the events.
// Each fact is stamped at the boundary that knows it (the agent knows which response issued which request; the retry loop knows
// which decision enabled which attempt), so causation never depends on labels, payload equality, timestamps or scheduling.
// Without a CaptureScope in the task (or on a RunSpec) nothing is collected. The default export holds no free text: names
// become capture-local aliases unless the caller declares them safe, and prompts, arguments, results and errors are never kept.
import Foundation
import os

/// An event's identity within one capture: 1, 2, 3, … in record order. Shown as `e<n>`.
public struct CaptureEventID: RawRepresentable, Hashable, Comparable, Codable, Sendable, CustomStringConvertible, ExpressibleByIntegerLiteral {
    public let rawValue: Int
    /// Wraps a capture-local number.
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Wraps a capture-local number.
    public init(integerLiteral value: Int) { rawValue = value }
    public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(Int.self) }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var description: String { "e\(rawValue)" }
}

/// A stable string code in a capture: an event kind, a relation, an outcome or a reason. Unknown values decode unchanged, so
/// an artifact from a newer writer keeps them; ``CaptureArtifact/unfamiliar`` lists them.
public protocol CaptureCodeValue: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
}

extension CaptureCodeValue {
    public init(from decoder: any Decoder) throws { self.init(rawValue: try decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }
}

/// What an event records.
public struct CaptureKind: CaptureCodeValue {
    public let rawValue: String
    /// Creates a kind from its stable code.
    public init(rawValue: String) { self.rawValue = rawValue }

    /// An agent turn began. A top-level turn is a root; a nested one is `calledBy` the tool execution that started it.
    public static let turnStarted = CaptureKind(rawValue: "turn.started")
    /// A turn ended (`endOf` its start, `producedBy` its final response when it answered).
    public static let turnEnded = CaptureKind(rawValue: "turn.ended")
    /// One attempt of a model call, as sent after `beforeLLM`. It `consumes` the tool results it delivers.
    public static let modelRequested = CaptureKind(rawValue: "model.requested")
    /// A model attempt threw.
    public static let modelFailed = CaptureKind(rawValue: "model.failed")
    /// The decision after a failed model attempt (`effective` is `retry` or `decline`).
    public static let modelRetry = CaptureKind(rawValue: "model.retry")
    /// The provider's completion, recorded before `afterLLM`; it carries the response's usage.
    public static let modelResponded = CaptureKind(rawValue: "model.responded")
    /// `afterLLM` replaced the completion.
    public static let completionTransformed = CaptureKind(rawValue: "completion.transformed")
    /// `beforeLLM` changed a delivered tool result so its consumption is unknown.
    public static let requestTransformed = CaptureKind(rawValue: "request.transformed")
    /// One logical tool request: a call in the effective completion.
    public static let toolRequested = CaptureKind(rawValue: "tool.requested")
    /// `beforeTool` rewrote the call.
    public static let toolRewritten = CaptureKind(rawValue: "tool.rewritten")
    /// A call-stage guardrail blocked or substituted the call; the tool did not run.
    public static let toolBlocked = CaptureKind(rawValue: "tool.blocked")
    /// The call was rejected before the tool body (unknown tool, invalid arguments).
    public static let toolRejected = CaptureKind(rawValue: "tool.rejected")
    /// An entry into the tool body: one attempt.
    public static let toolStarted = CaptureKind(rawValue: "tool.started")
    /// An attempt ended.
    public static let toolEnded = CaptureKind(rawValue: "tool.ended")
    /// The decision after a retryable tool failure, recorded for declines too.
    public static let toolRetry = CaptureKind(rawValue: "tool.retry")
    /// A request stopped by cancellation before, between or instead of attempts.
    public static let toolCancelled = CaptureKind(rawValue: "tool.cancelled")
    /// `afterTool` changed the answer.
    public static let resultTransformed = CaptureKind(rawValue: "result.transformed")
    /// The model-facing result of a request, after `afterTool` and the result guardrails.
    public static let toolResult = CaptureKind(rawValue: "tool.result")
    /// A guardrail threw; its error ended the turn.
    public static let guardrailThrew = CaptureKind(rawValue: "guardrail.threw")
    /// One attempt of a whole backend run.
    public static let backendStarted = CaptureKind(rawValue: "backend.attempt.started")
    /// A backend attempt ended.
    public static let backendEnded = CaptureKind(rawValue: "backend.attempt.ended")
    /// The decision to repeat a whole backend run.
    public static let backendRetry = CaptureKind(rawValue: "backend.retry")
    /// A response the provider's stream identified inside a backend run; the tools it requested are `issuedBy` it. It carries
    /// no usage: a backend run's usage is reported once, on its attempt's end.
    public static let providerResponded = CaptureKind(rawValue: "provider.responded")
    /// A tool the provider ran inside a backend run, as its stream reported it.
    public static let providerToolStarted = CaptureKind(rawValue: "provider.tool.started")
    /// The end of a provider tool, paired by the provider's tool id.
    public static let providerToolEnded = CaptureKind(rawValue: "provider.tool.ended")
    /// A repeated backend run stopped by cancellation while it waited.
    public static let backendCancelled = CaptureKind(rawValue: "backend.cancelled")
    /// Work behind a boundary the capture cannot see into (a backend run, a remote agent).
    public static let opaqueBoundary = CaptureKind(rawValue: "boundary.opaque")

    /// Every kind this version writes.
    public static let known: Set<CaptureKind> = [.turnStarted, .turnEnded, .modelRequested, .modelFailed, .modelRetry, .modelResponded,
                                                  .completionTransformed, .requestTransformed, .toolRequested, .toolRewritten, .toolBlocked,
                                                  .toolRejected, .toolStarted, .toolEnded, .toolRetry, .toolCancelled, .resultTransformed,
                                                  .toolResult, .guardrailThrew, .backendStarted, .backendEnded, .backendRetry, .backendCancelled,
                                                  .providerResponded, .providerToolStarted, .providerToolEnded, .opaqueBoundary]
}

/// How an event relates to an earlier one.
public struct CaptureRelation: CaptureCodeValue {
    public let rawValue: String
    /// Creates a relation from its stable code.
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Enclosure: a model attempt is part of its turn; a backend attempt is part of its caller.
    public static let partOf = CaptureRelation(rawValue: "partOf")
    /// A response answers a model attempt.
    public static let respondsTo = CaptureRelation(rawValue: "respondsTo")
    /// A tool request was issued by a response (`position` is its index in the response's calls).
    public static let issuedBy = CaptureRelation(rawValue: "issuedBy")
    /// An execution is an attempt of a request.
    public static let attemptOf = CaptureRelation(rawValue: "attemptOf")
    /// An end event closes a start event.
    public static let endOf = CaptureRelation(rawValue: "endOf")
    /// A retry decision was made after this failed attempt.
    public static let decidedAfter = CaptureRelation(rawValue: "decidedAfter")
    /// The next attempt was enabled by this retry decision.
    public static let enabledBy = CaptureRelation(rawValue: "enabledBy")
    /// A result came from this execution end, block or transformation.
    public static let producedBy = CaptureRelation(rawValue: "producedBy")
    /// A model attempt delivered this tool result (`position` among the delivered results; `disposition` when not consumed).
    public static let consumes = CaptureRelation(rawValue: "consumes")
    /// A nested turn was started by this tool execution.
    public static let calledBy = CaptureRelation(rawValue: "calledBy")
    /// The request or event a decision, block or cancellation concerns.
    public static let about = CaptureRelation(rawValue: "about")
    /// A transformation replaced this event's content.
    public static let transforms = CaptureRelation(rawValue: "transforms")
    /// The provider call behind a request that a middleware injected or rewrote; its target is unknown.
    public static let providerCall = CaptureRelation(rawValue: "providerCall")

    /// Every relation this version writes.
    public static let known: Set<CaptureRelation> = [.partOf, .respondsTo, .issuedBy, .attemptOf, .endOf, .decidedAfter, .enabledBy,
                                                      .producedBy, .consumes, .calledBy, .about, .transforms, .providerCall]
}

/// A stable code for an outcome, reason, verdict, origin, disposition or stage.
public struct CaptureCode: CaptureCodeValue {
    public let rawValue: String
    /// Creates a code.
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Succeeded.
    public static let ok = CaptureCode(rawValue: "ok")
    /// Failed in a way the tool declared retryable.
    public static let retryable = CaptureCode(rawValue: "retryable")
    /// Failed (a `FAIL:` answer or a rejection).
    public static let failed = CaptureCode(rawValue: "failed")
    /// Blocked by a guardrail.
    public static let blocked = CaptureCode(rawValue: "blocked")
    /// Ran, but a result guardrail rewrote or blocked what the model reads.
    public static let withheld = CaptureCode(rawValue: "withheld")
    /// Stopped by cancellation.
    public static let cancelled = CaptureCode(rawValue: "cancelled")
    /// Threw an error (its text is never kept).
    public static let thrown = CaptureCode(rawValue: "thrown")
    /// The tool is not registered.
    public static let unknownTool = CaptureCode(rawValue: "unknownTool")
    /// Arguments were missing or out of bounds.
    public static let invalidArguments = CaptureCode(rawValue: "invalidArguments")
    /// A time limit ended the work.
    public static let timeout = CaptureCode(rawValue: "timeout")
    /// An input or output guardrail blocked the turn.
    public static let guardrailBlocked = CaptureCode(rawValue: "guardrailBlocked")
    /// The turn hit its step limit.
    public static let stepLimit = CaptureCode(rawValue: "stepLimit")
    /// A transient backend failure.
    public static let transient = CaptureCode(rawValue: "transient")
    /// Retry or run again.
    public static let retry = CaptureCode(rawValue: "retry")
    /// Do not run again.
    public static let decline = CaptureCode(rawValue: "decline")
    /// No opinion.
    public static let pass = CaptureCode(rawValue: "pass")
    /// Came from the provider unchanged.
    public static let provider = CaptureCode(rawValue: "provider")
    /// Created or changed by a middleware.
    public static let transformed = CaptureCode(rawValue: "transformed")
    /// Delivered unchanged at its position.
    public static let consumed = CaptureCode(rawValue: "consumed")
    /// Removed from the request by `beforeLLM`.
    public static let removed = CaptureCode(rawValue: "removed")
    /// Not known: provenance was lost.
    public static let unknown = CaptureCode(rawValue: "unknown")
    /// A guardrail let it through.
    public static let allow = CaptureCode(rawValue: "allow")
    /// A guardrail blocked it.
    public static let block = CaptureCode(rawValue: "block")
    /// A guardrail substituted its own text.
    public static let substitute = CaptureCode(rawValue: "substitute")
    /// A guardrail threw.
    public static let threw = CaptureCode(rawValue: "threw")
    /// The tool-call stage.
    public static let toolCallStage = CaptureCode(rawValue: "toolCall")
    /// The tool-result stage.
    public static let toolResultStage = CaptureCode(rawValue: "toolResult")
    /// The input or output stage.
    public static let textStage = CaptureCode(rawValue: "text")
    /// A reason the caller defined; exported verbatim only when listed in ``CapturePrivacy/safeReasons``.
    public static let custom = CaptureCode(rawValue: "custom")
}

/// A typed link from an event to an earlier one.
public struct CaptureLink: Codable, Sendable, Hashable {
    /// What the target is to the event.
    public var relation: CaptureRelation
    /// The earlier event; nil when the fact exists but its identity is unknown (a provider that omits it).
    public var target: CaptureEventID?
    /// The target's position where order matters (a call in a response, a result in a request).
    public var position: Int?
    /// For `consumes`: `removed` or `unknown` when the result was not delivered unchanged; nil when it was.
    public var disposition: CaptureCode?

    /// Links to `target`.
    public init(_ relation: CaptureRelation, _ target: CaptureEventID?, position: Int? = nil, disposition: CaptureCode? = nil) {
        self.relation = relation
        self.target = target
        self.position = position
        self.disposition = disposition
    }
}

/// A response's usage in a capture. A count is nil when the provider did not report it; `cachedTokens` is part of `inputTokens`.
public struct CaptureUsage: Codable, Sendable, Equatable {
    /// Input tokens, cached ones included.
    public var inputTokens: Int?
    /// Cached input tokens.
    public var cachedTokens: Int?
    /// Output tokens.
    public var outputTokens: Int?
    /// Cost in US dollars, when known.
    public var costUsd: Double?
    /// Where the cost came from, when known.
    public var costSource: Usage.CostSource?

    /// Usage with each count present or unavailable.
    public init(inputTokens: Int? = nil, cachedTokens: Int? = nil, outputTokens: Int? = nil, costUsd: Double? = nil, costSource: Usage.CostSource? = nil) {
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.costUsd = costUsd
        self.costSource = costSource
    }

    /// A completion's usage, with the counts its provider did not report left nil.
    public init(_ u: Usage) {
        inputTokens = u.reported.contains(.input) ? u.input : nil
        cachedTokens = u.reported.contains(.cached) ? u.cached : nil
        outputTokens = u.reported.contains(.output) ? u.output : nil
        costUsd = u.costUsd
        costSource = u.costSource
    }
}

/// One recorded fact. Fields that do not apply are nil and absent from JSON. Times are monotonic nanoseconds since the
/// capture began. Every string is a stable code, a capture-local alias (`tool#1`) or a name the caller declared safe.
public struct CaptureEvent: Codable, Sendable, Equatable, Identifiable {
    /// Capture-local identity.
    public var id: CaptureEventID
    /// What happened.
    public var kind: CaptureKind
    /// The enclosing turn's start event, when there is one.
    public var turn: CaptureEventID?
    /// Monotonic nanoseconds since the capture began.
    public var atNs: UInt64
    /// True for a legitimate root: a top-level turn or a backend run with no caller.
    public var root: Bool?
    /// Typed links to earlier events.
    public var links: [CaptureLink] = []
    /// The agent, tool or backend: an alias unless declared safe.
    public var name: String?
    /// The turn's thread, always as an alias.
    public var thread: String?
    /// Agent nesting depth (turns).
    public var depth: Int?
    /// Model step within the turn, from 1.
    public var step: Int?
    /// Attempt number, from 1.
    public var attempt: Int?
    /// Attempts allowed, the first included, when the deciding policy has a budget.
    public var budget: Int?
    /// Index of a call in its response.
    public var position: Int?
    /// The provider's id for a call or a response: an alias, `unknown`, or verbatim when the caller allowed it.
    public var providerId: String?
    /// How it ended.
    public var outcome: CaptureCode?
    /// Why: an error code, a decline reason, a cancellation.
    public var reason: CaptureCode?
    /// The deciding component's type name (a code identifier).
    public var source: String?
    /// What a retry policy answered: `retry`, `decline` or `pass`.
    public var requested: CaptureCode?
    /// What the agent did: `retry` or `decline`.
    public var effective: CaptureCode?
    /// Wait before the next attempt, in nanoseconds.
    public var delayNs: UInt64?
    /// Elapsed nanoseconds from the matching start event.
    public var durationNs: UInt64?
    /// `provider` or `transformed`.
    public var origin: CaptureCode?
    /// For a result: `withheld` when a result guardrail rewrote or blocked it.
    public var disposition: CaptureCode?
    /// Guardrail stage.
    public var stage: CaptureCode?
    /// Guardrail verdict.
    public var verdict: CaptureCode?
    /// The deciding guardrail: an alias unless declared safe.
    public var guardrail: String?
    /// The model: an alias unless declared safe.
    public var model: String?
    /// Usage reported for this event: a model response's, a backend attempt's, or (on a backend turn's end) the run's total.
    public var usage: CaptureUsage?
    /// An execution that hands the request to another agent (its turn, if observable, is `calledBy` this event).
    public var delegates: Bool?

    /// An event with no details yet.
    public init(id: CaptureEventID, kind: CaptureKind, turn: CaptureEventID?, atNs: UInt64, links: [CaptureLink] = []) {
        self.id = id
        self.kind = kind
        self.turn = turn
        self.atNs = atNs
        self.links = links
    }

    /// The first link with `relation`.
    public func link(_ relation: CaptureRelation) -> CaptureLink? { links.first { $0.relation == relation } }
}

/// Which caller and provider strings the capture keeps verbatim. Everything else is replaced by a capture-local alias.
public struct CapturePrivacy: Sendable, Equatable {
    /// Agent, tool, model and guardrail names that are safe to export as they are.
    public var safeNames: Set<String>
    /// Keep provider tool-call ids verbatim instead of `call#n`.
    public var verbatimProviderIds: Bool
    /// Caller-defined retry reasons (``ToolRetryDecision/Reason``) that are safe to export; any other is exported as `custom`.
    public var safeReasons: Set<String>

    /// Aliases every name and provider id unless listed or allowed, and exports custom reasons as `custom`.
    public init(safeNames: Set<String> = [], verbatimProviderIds: Bool = false, safeReasons: Set<String> = []) {
        self.safeNames = safeNames
        self.verbatimProviderIds = verbatimProviderIds
        self.safeReasons = safeReasons
    }
}

/// How much one capture keeps. Evidence past a limit is dropped and counted, never silently lost.
public struct CaptureLimits: Codable, Sendable, Equatable {
    /// Events kept; later ones are dropped and counted per turn.
    public var maxEvents: Int
    /// Links kept per event; a model request links every tool result it delivers.
    public var maxLinks: Int
    /// Characters kept of a safe name or source.
    public var maxStringLength: Int

    /// Bounds a capture.
    public init(maxEvents: Int = 10_000, maxLinks: Int = 128, maxStringLength: Int = 64) {
        self.maxEvents = max(1, maxEvents)
        self.maxLinks = max(1, maxLinks)
        self.maxStringLength = max(8, maxStringLength)
    }
}

/// A capture handle that travels with work: in a task (``current``) or on a value that crosses a synchronous boundary
/// (a backend's `RunSpec`). `parent` is the event that started the work, nil for top-level work.
public struct CaptureScope: Sendable {
    /// The capture that records.
    public let session: CaptureSession
    /// The event that encloses or started the work.
    public let parent: CaptureEventID?
    /// The agent turn the work belongs to, when it runs inside one (a backend run under a `BackendAgent`).
    public let turn: CaptureEventID?

    /// The capture in effect for the current task, or nil when nothing is captured.
    public static let current = TaskLocal<CaptureScope?>(wrappedValue: nil)

    /// The same capture and turn, under `parent`.
    public func child(_ parent: CaptureEventID?) -> CaptureScope { CaptureScope(session: session, parent: parent, turn: turn) }

    /// The same capture, under `parent`, inside `turn`.
    @_spi(Internal) public func child(_ parent: CaptureEventID?, turn: CaptureEventID?) -> CaptureScope {
        CaptureScope(session: session, parent: parent, turn: turn)
    }

    init(session: CaptureSession, parent: CaptureEventID?, turn: CaptureEventID? = nil) {
        self.session = session
        self.parent = parent
        self.turn = turn
    }
}

/// An opt-in, bounded recording of agent turns, queried while it runs and exported once finalized.
///
/// ```swift
/// let capture = CaptureSession(scenario: "build-log", privacy: CapturePrivacy(safeNames: ["read_build_log"]))
/// let answer = try await capture.run { try await agent.respond(input) }
/// let artifact = capture.finalize()
/// let retry = try artifact.single(.toolStarted) { $0.attempt == 2 }
/// print(artifact.why(retry.id))           // e12 tool.started ← enabledBy e11 tool.retry ← …
/// try artifact.jsonData().write(to: url)
/// ```
///
/// Turns started inside ``run(isolation:_:)`` or ``bind(_:)`` record into this capture, nested agent turns included. Two captures that
/// run at once stay separate even on the same agent and thread. The body's result or error is returned unchanged; whatever
/// was recorded before a throw or a cancellation stays.
public final class CaptureSession: Sendable {
    /// A label the caller chose for what is captured; exported verbatim.
    public let scenario: String?
    /// What is exported verbatim.
    public let privacy: CapturePrivacy
    /// How much is kept.
    public let limits: CaptureLimits
    let started = ContinuousClock.now
    let state = OSAllocatedUnfairLock(initialState: State())

    struct State {
        var events: [CaptureEvent] = []
        var next = 1
        var droppedEvents = 0, droppedLinks = 0, late = 0, droppedNoTurn = 0
        var droppedByTurn: [CaptureEventID: Int] = [:]   // retained turns only, so bounded by maxEvents
        var retainedTurns: Set<CaptureEventID> = []
        var aliases: [String: String] = [:]
        var counters: [String: Int] = [:]
        var finalized: CaptureArtifact?
    }

    /// A capture that records nothing until work runs in its scope.
    public init(scenario: String? = nil, privacy: CapturePrivacy = CapturePrivacy(), limits: CaptureLimits = CaptureLimits()) {
        self.scenario = scenario
        self.privacy = privacy
        self.limits = limits
    }

    /// The top-level scope, for work that crosses a synchronous boundary (set it on `RunSpec.capture`).
    public var scope: CaptureScope { CaptureScope(session: self, parent: nil) }

    /// Whether the capture still records: true until ``finalize()``.
    public var isActive: Bool { state.withLock { $0.finalized == nil } }

    /// Records the turns `body` starts and returns its result or error unchanged.
    public func run<T>(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T) async rethrows -> T {
        try await CaptureScope.current.withValue(scope) { try await body() }
    }

    /// Records the turns started by work `body` creates synchronously, such as an agent's stream: its task inherits the scope.
    ///
    /// ```swift
    /// for try await event in capture.bind({ agent.stream(input) }) { … }
    /// ```
    public func bind<T>(_ body: () throws -> T) rethrows -> T {
        try CaptureScope.current.withValue(scope, operation: body)
    }

    /// The events so far, consistent at one instant. `open` is true until ``finalize()``.
    public func snapshot() -> CaptureArtifact {
        state.withLock { s in s.finalized ?? artifact(s, open: true) }
    }

    /// Stops recording and returns the artifact. Later calls return the same artifact; later records are counted in ``late``.
    @discardableResult public func finalize() -> CaptureArtifact {
        state.withLock { s in
            if let done = s.finalized { return done }
            let a = artifact(s, open: false)
            s.finalized = a
            return a
        }
    }

    /// Records that arrived after ``finalize()`` and were not kept.
    public var late: Int { state.withLock { $0.late } }

    /// Why an event happened, from the events so far.
    public func why(_ id: CaptureEventID) -> CaptureWhy { snapshot().why(id) }

    /// What an event cost, from the events so far.
    public func cost(_ id: CaptureEventID) -> CaptureCost { snapshot().cost(id) }

    func artifact(_ s: State, open: Bool) -> CaptureArtifact {
        CaptureArtifact(scenario: scenario.map { String($0.prefix(limits.maxStringLength)) }, open: open, limits: limits,
                        dropped: CaptureArtifact.Dropped(events: s.droppedEvents, links: s.droppedLinks, late: s.late, noTurn: s.droppedNoTurn,
                                                         byTurn: s.droppedByTurn.map { .init(turn: $0.key, events: $0.value) }.sorted { $0.turn < $1.turn }),
                        events: s.events)
    }

    /// Monotonic nanoseconds since the capture began.
    @_spi(Internal) public func elapsedNs() -> UInt64 {
        let d = ContinuousClock.now - started
        let (s, atto) = d.components
        return UInt64(max(0, s)) &* 1_000_000_000 &+ UInt64(max(0, atto) / 1_000_000_000)
    }

    /// Records one event and returns its id. Past ``CaptureLimits/maxEvents`` the id is still allocated (so later links to it
    /// read as evicted), nothing else is kept, and the drop is counted: per turn for a retained turn, under `noTurn` for work
    /// outside any turn, and otherwise only in the total (the turn itself was not kept). After ``finalize()`` it counts as ``late``.
    @_spi(Internal) @discardableResult
    public func record(_ kind: CaptureKind, turn: CaptureEventID?, links: [CaptureLink] = [], root: Bool = false,
                       _ fill: (inout CaptureEvent) -> Void = { _ in }) -> CaptureEventID {
        if let id = state.withLock({ drop(&$0, kind, turn) }) { return id }   // full: fill nothing, so no alias is created
        var e = CaptureEvent(id: 0, kind: kind, turn: turn, atNs: elapsedNs(), links: Array(links.prefix(limits.maxLinks)))
        if root { e.root = true }
        fill(&e)                                       // outside the lock: filling may ask for aliases
        let event = e, extraLinks = max(0, links.count - limits.maxLinks)
        return state.withLock { s in
            if let id = drop(&s, kind, turn) { return id }   // filled up meanwhile
            let id = CaptureEventID(rawValue: s.next)
            s.next += 1
            var kept = event
            kept.id = id
            s.droppedLinks += extraLinks
            s.events.append(kept)
            if kind == .turnStarted { s.retainedTurns.insert(id) }
            return id
        }
    }

    /// Counts an event that is not kept (after finalizing, or past the event limit) and returns its id; nil when it can be kept.
    func drop(_ s: inout State, _ kind: CaptureKind, _ turn: CaptureEventID?) -> CaptureEventID? {
        let id = CaptureEventID(rawValue: s.next)
        if s.finalized != nil { s.next += 1; s.late += 1; return id }
        guard s.events.count >= limits.maxEvents else { return nil }
        s.next += 1
        s.droppedEvents += 1
        if let turn { if s.retainedTurns.contains(turn) { s.droppedByTurn[turn, default: 0] += 1 } }
        else if kind != .turnStarted { s.droppedNoTurn += 1 }
        return id
    }

    /// Nanoseconds since a recorded event, for durations; nil when it was not kept.
    @_spi(Internal) public func since(_ id: CaptureEventID?) -> UInt64? {
        guard let id else { return nil }
        let at = state.withLock { s in s.events.last { $0.id == id }?.atNs }
        return at.map { elapsedNs() &- $0 }
    }

    /// A name as exported: verbatim when declared safe, else a stable alias such as `tool#1` within this capture.
    @_spi(Internal) public func name(_ value: String, _ space: String) -> String {
        if privacy.safeNames.contains(value) { return String(value.prefix(limits.maxStringLength)) }
        return alias(value, space)
    }

    /// A provider id as exported: `unknown` when missing, verbatim when allowed, else `call#n`.
    @_spi(Internal) public func providerId(_ value: String) -> String {
        if value.isEmpty { return CaptureCode.unknown.rawValue }
        return privacy.verbatimProviderIds ? String(value.prefix(limits.maxStringLength)) : alias(value, "call")
    }

    /// A retry reason as exported: a built-in reason or one listed in ``CapturePrivacy/safeReasons`` verbatim, else `custom`.
    @_spi(Internal) public func reason(_ r: ToolRetryDecision.Reason) -> CaptureCode {
        ToolRetryDecision.Reason.builtIn.contains(r) || privacy.safeReasons.contains(r.rawValue)
            ? CaptureCode(rawValue: String(r.rawValue.prefix(limits.maxStringLength))) : .custom
    }

    /// A code identifier (a type name), cut to the string limit.
    @_spi(Internal) public func code(_ value: String) -> String { String(value.prefix(limits.maxStringLength)) }

    /// A capture-local alias such as `thread#1`, whatever the privacy settings: for values never exported verbatim.
    @_spi(Internal) public func alias(_ value: String, _ space: String) -> String {
        state.withLock { s in
            let key = space + "\u{0}" + value
            if let a = s.aliases[key] { return a }
            let n = (s.counters[space] ?? 0) + 1
            s.counters[space] = n
            let a = "\(space)#\(n)"
            s.aliases[key] = a
            return a
        }
    }
}

extension CaptureCode {
    /// The code for an error that ended a turn or an attempt. The error's text is never kept.
    @_spi(Internal) public static func of(_ error: any Error) -> CaptureCode {
        if error is CancellationError { return .cancelled }
        if case .cancelled? = error as? SwilError { return .cancelled }
        if error is RetryableToolError { return .retryable }
        if error is GuardrailBlocked { return .guardrailBlocked }
        return .thrown
    }
}
