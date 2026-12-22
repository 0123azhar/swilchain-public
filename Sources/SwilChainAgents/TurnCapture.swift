// The agent side of run capture: one turn's handle, and the handles that carry a tool request's identity from the response
// through dispatch (task group or synchronous queue) and back to message assembly. Every function here is a no-op without a
// capture, so a turn that is not captured collects nothing.
import Foundation
@_spi(Internal) import SwilChainCore

/// One captured turn: the session and the turn's start event.
struct TurnCapture: Sendable {
    let session: CaptureSession
    let turn: CaptureEventID

    /// Starts a turn in the task's capture, nil when the task is not captured.
    static func begin(agent: String, thread: String, depth: Int) -> TurnCapture? {
        guard let scope = CaptureScope.current.get(), scope.session.isActive else { return nil }
        let s = scope.session
        let id = s.record(.turnStarted, turn: nil, links: scope.parent.map { [CaptureLink(.calledBy, $0)] } ?? [], root: scope.parent == nil) {
            $0.name = s.name(agent, "agent")
            $0.thread = s.alias(thread, "thread")
            $0.depth = depth
        }
        return TurnCapture(session: s, turn: id)
    }

    @discardableResult
    func record(_ kind: CaptureKind, _ links: [CaptureLink] = [], _ fill: (inout CaptureEvent) -> Void = { _ in }) -> CaptureEventID {
        session.record(kind, turn: turn, links: links, fill)
    }

    func name(_ value: String, _ space: String) -> String { session.name(value, space) }

    /// Records that a backend run starts in this turn, opaque to capture, and returns the scope the backend records in.
    func backend(_ engine: String) -> CaptureScope {
        let boundary = record(.opaqueBoundary, [CaptureLink(.partOf, turn)]) {
            $0.reason = CaptureCode(rawValue: "backend")
            $0.name = name(engine, "backend")
        }
        return session.scope.child(boundary, turn: turn)
    }

    /// The turn's end; `final` is the response that answered, `usage` a backend run's reported total.
    func end(_ error: (any Error)?, final: CaptureEventID? = nil, usage: CaptureUsage? = nil) {
        record(.turnEnded, [CaptureLink(.endOf, turn)] + (final.map { [CaptureLink(.producedBy, $0)] } ?? [])) {
            $0.outcome = error.map { ToolAgent.code($0) == .cancelled ? .cancelled : .failed } ?? .ok
            $0.reason = error.map(ToolAgent.code)
            $0.durationNs = session.since(turn)
            $0.usage = usage
        }
    }
}

/// A tool result the next model attempt should deliver: kept in memory only, to check that `beforeLLM` left it in place.
struct Delivered: Sendable {
    let result: CaptureEventID
    let callId: String
    let index: Int
    let text: String
}

/// A tool's answer and its captured result event.
struct ToolAnswer: Sendable {
    var text: String
    var result: CaptureEventID?
}

/// One entry, or rejection, at the tool body.
struct Attempt: Sendable {
    var text: String
    var error: (any Error)?
    var rejection: CaptureCode?
    var ended: CaptureEventID?
}

/// Records one attempt of one request; every method does nothing without a capture. Safe to use on the tool queue.
struct AttemptRecorder: Sendable {
    let cap: TurnCapture?
    let request: CaptureEventID?
    let tool: String
    let attempt: Int
    let enabledBy: CaptureEventID?
    let delegates: Bool

    func rejected(_ code: CaptureCode) -> CaptureEventID? {
        cap?.record(.toolRejected, links([.about])) { $0.name = cap?.name(tool, "tool"); $0.attempt = attempt; $0.reason = code; $0.outcome = .failed }
    }

    func started() -> CaptureEventID? {
        guard let cap else { return nil }
        var l = links([.attemptOf])
        if let enabledBy { l.append(CaptureLink(.enabledBy, enabledBy)) }
        return cap.record(.toolStarted, l) {
            $0.name = cap.name(tool, "tool")
            $0.attempt = attempt
            if delegates { $0.delegates = true }
        }
    }

    func ended(_ started: CaptureEventID?, _ a: Attempt) -> CaptureEventID? {
        guard let cap, let started else { return nil }
        return cap.record(.toolEnded, [CaptureLink(.endOf, started)]) {
            $0.name = cap.name(tool, "tool")
            $0.attempt = attempt
            if let e = a.error {
                $0.outcome = e is RetryableToolError ? .retryable : .failed
                $0.reason = ToolAgent.code(e)
            } else { $0.outcome = a.text.hasPrefix("FAIL:") ? .failed : .ok }
            $0.durationNs = cap.session.since(started)
        }
    }

    func cancelled() {
        cap?.record(.toolCancelled, links([.about]) + (enabledBy.map { [CaptureLink(.decidedAfter, $0)] } ?? [])) {
            $0.attempt = attempt
            $0.reason = .cancelled
            $0.outcome = .cancelled
        }
    }

    /// The scope a tool body runs in: nested agent turns are `calledBy` the execution; other captured work belongs to this turn.
    func scope(_ started: CaptureEventID?) -> CaptureScope? {
        guard let cap, let started else { return nil }
        return cap.session.scope.child(started, turn: cap.turn)
    }

    private func links(_ relations: [CaptureRelation]) -> [CaptureLink] { request.map { r in relations.map { CaptureLink($0, r) } } ?? [] }
}

extension ToolAgent {
    /// The capture code of an error that ended a turn or an attempt.
    static func code(_ error: any Error) -> CaptureCode { error is StepLimitExceeded ? .stepLimit : CaptureCode.of(error) }

    /// Whether two completions carry the same tool calls and text.
    static func same(_ a: Completion, _ b: Completion) -> Bool {
        a.message.toolCalls.count == b.message.toolCalls.count
            && zip(a.message.toolCalls, b.message.toolCalls).allSatisfy { $0.id == $1.id && $0.name == $1.name && $0.arguments == $1.arguments }
            && text(a.message) == text(b.message)
    }

    /// How a delivered result reached the effective request: nil (unchanged at its index), `removed`, or `unknown`.
    static func disposition(_ d: Delivered, in request: CompletionRequest) -> CaptureCode? {
        let m = request.messages
        if m.indices.contains(d.index), m[d.index].role == .tool, m[d.index].toolCallId == d.callId, text(m[d.index]) == d.text { return nil }
        return m.contains { $0.toolCallId == d.callId } ? .unknown : .removed
    }
}
