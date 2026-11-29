// A Tracer that hands spans to the system: each span is a signpost interval (Instruments shows turns, model calls and tool calls
// on a timeline) and one unified-log entry when it ends.
import Foundation
import os
@_spi(Internal) import SwilChainCore

/// Writes each span to the unified log when it ends, and marks it as a signpost interval for Instruments' os_signpost track.
///
/// ```swift
/// let agent = try await ToolAgent(name: "helper", llm: claude) {
///     Instructions("Answer briefly.")
///     Tracing(OSLogTracer())
/// }
/// // log stream --predicate 'subsystem == "SwilChain" && category == "spans"'
/// ```
///
/// Kinds, names, durations and token counts are logged public; error texts private. Spans that are opened and never closed are
/// forgotten oldest first beyond `maxOpenSpans`.
public actor OSLogTracer: Tracer {
    struct Open {
        let kind: String, name: String, started: Double, state: OSSignpostIntervalState
    }

    let logger: Logger
    let signposter: OSSignposter
    let maxOpenSpans: Int
    var last = 0
    var open: [Int: Open] = [:]

    /// Logs to `subsystem` and `category`, keeping at most `maxOpenSpans` spans open.
    public init(subsystem: String = "SwilChain", category: String = "spans", maxOpenSpans: Int = 10_000) {
        logger = Logger(subsystem: subsystem, category: category)
        signposter = OSSignposter(subsystem: subsystem, category: category)
        self.maxOpenSpans = max(1, maxOpenSpans)
    }

    public func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) -> Int {
        if open.count >= maxOpenSpans, let oldest = open.keys.min() { open[oldest] = nil }
        last += 1
        let state = signposter.beginInterval("span", id: signposter.makeSignpostID(), "\(kind, privacy: .public) \(name, privacy: .public)")
        open[last] = Open(kind: kind, name: name, started: started ?? now(), state: state)
        return last
    }

    public func closeSpan(_ id: Int, _ end: SpanEnd) {
        guard let o = open.removeValue(forKey: id) else { return }
        signposter.endInterval("span", o.state, "\(end.ok ? "ok" : "failed", privacy: .public)")
        let seconds = max(0, (end.ended ?? now()) - o.started)
        var usage = ""
        if let i = end.usage["input"].optInt, let out = end.usage["output"].optInt { usage = " in=\(i) out=\(out)" }
        if let c = end.costUsd, c > 0 { usage += String(format: " $%.4f", c) }
        if end.ok {
            logger.info("\(o.kind, privacy: .public) \(o.name, privacy: .public) \(seconds, format: .fixed(precision: 3), privacy: .public)s\(usage, privacy: .public)")
        } else {
            logger.error("\(o.kind, privacy: .public) \(o.name, privacy: .public) failed after \(seconds, format: .fixed(precision: 3), privacy: .public)s: \(end.error, privacy: .private)")
        }
    }

    /// Spans opened and not yet closed.
    public var openSpans: Int { open.count }
}
