// A Tracer that exports spans to an OpenTelemetry collector over OTLP/HTTP with JSON encoding, so agent traces show up in Jaeger,
// Grafana Tempo, Honeycomb, Datadog or any other OTLP backend without an SDK dependency. Spans are batched; the queue is bounded.
import Foundation
@_spi(Internal) import SwilChainCore

/// Exports spans in batches to an OTLP/HTTP endpoint (`POST …/v1/traces`, JSON).
///
/// ```swift
/// let tracer = OpenTelemetryTracer(serviceName: "research-assistant")      // http://localhost:4318/v1/traces
/// let agent = try await ToolAgent(name: "researcher", llm: claude) {
///     Instructions("Cite sources as [n].")
///     Tracing(tracer)
/// }
/// …
/// try await tracer.flush()                                                 // before the process exits
/// ```
///
/// Batches are exported one at a time, in the order their spans ended, so at most `maxQueue` spans wait and at most
/// `batchSize` are being exported.
///
/// A span opened without a parent, or under a span this tracer does not know, starts a trace; spans opened under it join that
/// trace. Spans carry the OpenTelemetry GenAI attributes: `gen_ai.operation.name` (`invoke_agent`, `chat`, `execute_tool`),
/// `gen_ai.agent.name`, `gen_ai.tool.name`, `gen_ai.provider.name`, `gen_ai.request.model`, `gen_ai.response.model` and
/// `gen_ai.usage.input_tokens` / `output_tokens`, plus `swilchain.*` attributes for the rest. Error texts are redacted.
///
/// Ended spans wait in a queue. A batch is sent when `batchSize` spans wait, or `flushInterval` after the first one started to
/// wait. At most `maxQueue` spans wait: beyond that the oldest are dropped, as are the spans of a batch that fails to send, and
/// ``dropped`` counts them.
public actor OpenTelemetryTracer: Tracer {
    struct Open {
        let traceId: String, spanId: String, parentSpanId: String?, kind: String, name: String, attrs: SpanAttributes, started: Double
    }

    let resource: JSON
    let batchSize: Int, maxQueue: Int, maxOpenSpans: Int
    let flushInterval: Duration
    let redactor: Redactor
    let export: @Sendable (JSON) async throws -> Void
    var last = 0
    var open: [Int: Open] = [:]
    var queue: [JSON] = []
    var timer: Task<Void, Never>?
    /// The task exporting batches one after another, while there is something to send.
    var sender: Task<Void, Never>?
    /// Spans ever queued: the span queued `n`th has sequence number `n`. The queue holds the last `queue.count` of them.
    var queued = 0
    /// The sequence numbers of the batch being exported.
    var exporting: ClosedRange<Int>?
    /// The sender also sends a batch smaller than `batchSize` while its first span's number is at most this.
    var drainThrough = 0
    /// Flush calls waiting until no span up to `through` is queued or exporting, with the first export error among their spans.
    var flushes: [Int: (through: Int, error: Error?, done: CheckedContinuation<Void, Error>)] = [:]
    var lastFlush = 0
    /// Spans lost to a full queue or a failed export.
    public private(set) var dropped = 0

    /// Exports to `endpoint` with `headers` (an API key, for instance). `resource` adds resource attributes to `service.name`.
    /// `export` replaces the HTTP POST of each request body, for tests or another transport.
    public init(serviceName: String, endpoint: URL = URL(string: "http://localhost:4318/v1/traces")!, headers: [String: String] = [:],
                resource: [String: String] = [:], batchSize: Int = 64, maxQueue: Int = 2048, flushInterval: Duration = .seconds(5),
                maxOpenSpans: Int = 10_000, redactor: Redactor = .standard, export: (@Sendable (JSON) async throws -> Void)? = nil) {
        self.resource = ["attributes": .array((resource.merging(["service.name": serviceName]) { $1 }).sorted { $0.key < $1.key }
            .map { Self.attribute($0.key, .string($0.value)) })]
        self.batchSize = max(1, batchSize)
        self.maxQueue = max(self.batchSize, maxQueue)
        self.flushInterval = flushInterval
        self.maxOpenSpans = max(1, maxOpenSpans)
        self.redactor = redactor
        self.export = export ?? Self.post(to: endpoint, headers: headers)
    }

    public func openSpan(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) -> Int {
        if open.count >= maxOpenSpans, let oldest = open.keys.min() { open[oldest] = nil }
        last += 1
        let up = parent.flatMap { open[$0] }
        open[last] = Open(traceId: up?.traceId ?? randomHex(16), spanId: randomHex(8), parentSpanId: up?.spanId, kind: kind, name: name,
                          attrs: attrs, started: started ?? now())
        return last
    }

    public func closeSpan(_ id: Int, _ end: SpanEnd) {
        guard let o = open.removeValue(forKey: id) else { return }
        queue.append(span(o, end))
        queued += 1
        if queue.count > maxQueue {
            dropped += queue.count - maxQueue
            queue.removeFirst(queue.count - maxQueue)
            settleFlushes()
        }
        if queue.count >= batchSize {
            startSender()
        } else if timer == nil {
            let interval = flushInterval
            timer = Task {
                try? await Task.sleep(for: interval)
                if !Task.isCancelled { self.timerFired() }   // flush cancelled it: a later span waits for its own timer
            }
        }
    }

    /// Returns once every span that ended before the call has been exported or dropped, including a batch that was already
    /// being exported. Spans that end during the call are sent as usual but are not waited for. Throws the first export error
    /// among the batches it waited for, after the rest were sent; the spans of a failed batch are dropped.
    ///
    /// Cancelling the calling task makes `flush` stop waiting and throw `CancellationError`, whether or not an export has
    /// started. The spans are still sent: an export that is running is not cancelled.
    public func flush() async throws {
        timer?.cancel()
        timer = nil
        let through = queued
        drainThrough = max(drainThrough, through)
        startSender()
        if sent(through: through) { return }
        lastFlush += 1
        let id = lastFlush
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { return done.resume(throwing: CancellationError()) }
                flushes[id] = (through, nil, done)
            }
        } onCancel: {
            Task { await self.cancelFlush(id) }
        }
    }

    /// Spans ended and not yet sent.
    public var waiting: Int { queue.count }

    func timerFired() {
        timer = nil
        drainThrough = max(drainThrough, queued)
        startSender()
    }

    func startSender() {
        guard sender == nil, nextBatch() != nil else { return }
        sender = Task { await self.send() }
    }

    /// The batch to send next: `batchSize` waiting spans, or fewer when a flush or the timer asked for them.
    func nextBatch() -> [JSON]? {
        guard !queue.isEmpty, queue.count >= batchSize || queued - queue.count + 1 <= drainThrough else { return nil }
        return Array(queue.prefix(batchSize))
    }

    /// Exports batches one at a time until none is due.
    func send() async {
        while let batch = nextBatch() {
            let first = queued - queue.count + 1
            queue.removeFirst(batch.count)
            exporting = first...(first + batch.count - 1)
            do { try await export(body(batch)) } catch {
                dropped += batch.count
                for (id, f) in flushes where f.through >= first && f.error == nil { flushes[id]?.error = error }
            }
            exporting = nil
            settleFlushes()
        }
        sender = nil
    }

    /// Whether no span numbered up to `through` is queued or being exported.
    func sent(through: Int) -> Bool {
        (exporting.map { $0.lowerBound > through } ?? true) && (queue.isEmpty || queued - queue.count + 1 > through)
    }

    func settleFlushes() {
        for (id, f) in flushes where sent(through: f.through) {
            flushes[id] = nil
            if let error = f.error { f.done.resume(throwing: error) } else { f.done.resume() }
        }
    }

    func cancelFlush(_ id: Int) { flushes.removeValue(forKey: id)?.done.resume(throwing: CancellationError()) }

    /// The OTLP request body for `spans`.
    func body(_ spans: [JSON]) -> JSON {
        ["resourceSpans": [["resource": resource, "scopeSpans": [["scope": ["name": "SwilChain"], "spans": .array(spans)]]]]]
    }

    /// One span in OTLP/JSON: hex ids, times in Unix nanoseconds as strings, status ERROR (2) for a failure, else unset.
    func span(_ o: Open, _ end: SpanEnd) -> JSON {
        let a = o.attrs, u = end.usage
        let model = a.model ?? end.model
        var attrs: [JSON] = [Self.attribute("swilchain.span.kind", .string(o.kind))]
        func add(_ key: String, _ value: JSON?) { if let v = value, !v.isNull, v != "" { attrs.append(Self.attribute(key, v)) } }
        let operation = ["agent": "invoke_agent", "llm": "chat", "tool": "execute_tool"][o.kind]
        add("gen_ai.operation.name", operation.map(JSON.string))
        if o.kind == "agent" { add("gen_ai.agent.name", .string(o.name)) }
        if o.kind == "tool" { add("gen_ai.tool.name", .string(o.name)) }
        add("gen_ai.provider.name", (end.provider ?? a.provider).map(JSON.string))
        add("gen_ai.request.model", a.model.map(JSON.string))
        add("gen_ai.response.model", end.model.map(JSON.string))
        add("gen_ai.usage.input_tokens", u["input"].optInt.map(JSON.int))
        add("gen_ai.usage.output_tokens", u["output"].optInt.map(JSON.int))
        add("swilchain.usage.cached_tokens", u["cached"].optInt.map(JSON.int))
        add("swilchain.cost_usd", end.costUsd.map(JSON.double))
        add("swilchain.run", a.run.map(JSON.int))
        add("swilchain.scope", a.scope.map(JSON.string))
        add("swilchain.ref", a.ref.map(JSON.string))
        let name: String
        switch o.kind {
        case "llm": name = "chat \(model ?? o.name)"
        case "agent", "tool": name = "\(operation ?? o.kind) \(o.name)"
        default: name = "\(o.kind) \(o.name)"
        }
        var s: JSON = ["traceId": .string(o.traceId), "spanId": .string(o.spanId), "name": .string(name), "kind": o.kind == "llm" ? 3 : 1,
                       "startTimeUnixNano": .string(Self.nanos(o.started)), "endTimeUnixNano": .string(Self.nanos(max(o.started, end.ended ?? now()))),
                       "attributes": .array(attrs)]
        if let p = o.parentSpanId { s["parentSpanId"] = .string(p) }
        if !end.ok { s["status"] = ["code": 2, "message": .string(redactor.redact(end.error).cut(400))] }
        return s
    }

    static func attribute(_ key: String, _ value: JSON) -> JSON {
        switch value {
        case .int(let i): ["key": .string(key), "value": ["intValue": .string(String(i))]]
        case .double(let d): ["key": .string(key), "value": ["doubleValue": .double(d)]]
        case .bool(let b): ["key": .string(key), "value": ["boolValue": .bool(b)]]
        default: ["key": .string(key), "value": ["stringValue": .string(value.str ?? value.dump())]]
        }
    }

    static func nanos(_ seconds: Double) -> String { String(UInt64(max(0, seconds) * 1_000_000_000)) }

    /// POSTs each body as JSON; any answer other than 2xx is an error.
    static func post(to endpoint: URL, headers: [String: String]) -> @Sendable (JSON) async throws -> Void {
        let session = URLSession(configuration: .ephemeral)
        return { body in
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            request.httpBody = Data(body.dump().utf8)
            let (_, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw SwilError.transport("OTLP export HTTP \(status)") }
        }
    }
}
