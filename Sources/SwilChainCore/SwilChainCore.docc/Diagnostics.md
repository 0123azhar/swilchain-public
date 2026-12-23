# Diagnosing a run

Capture what an agent turn did, select one event, ask why it happened and what it cost, and keep the evidence as a file.

## Overview

A ``CaptureSession`` records agent turns started in its scope. Each fact is recorded where it is known: the agent records which
response issued which tool request, and the retry loop records which decision enabled which attempt. The links between events
are typed (``CaptureRelation``), so "why" means a recorded decision or data dependency, never a model's private reasoning.
Capture is opt-in. Without a session in scope, agents collect nothing.

```swift
import SwilChainCore
import SwilChainAgents

let capture = CaptureSession(scenario: "build-log",
                             privacy: CapturePrivacy(safeNames: ["builder", "read_build_log"]))
let answer = try await capture.run { try await agent.respond(input) }
let artifact = capture.finalize()

// Select by structure: the first response's first request, and its second attempt.
let first = try artifact.single(.modelResponded) { $0.step == 1 }
let request = try artifact.toolRequest(issuedBy: first.id, position: 0)
guard let retried = artifact.executions(of: request.id).dropFirst().first else { return }   // no second attempt

print(artifact.why(retried.id))
// e12 tool.started ← enabledBy e11 tool.retry ← decidedAfter e10 tool.ended ← endOf e6 tool.started
//   ← attemptOf e4 tool.requested ← issuedBy e3 model.responded ← respondsTo e2 model.requested ← partOf e1 turn.started (root)
print(artifact.successors(of: retried.id))   // its end, its result, the model call that read it, the answer, the turn's end
print(artifact.cost(request.id))             // e4, elapsed … ns, 2 executions

try artifact.jsonData().write(to: url)
let saved = try CaptureArtifact.decode(Data(contentsOf: url))   // the same questions work offline
```

Use ``CaptureSession/bind(_:)`` for a streamed turn: the stream's task inherits the capture.

```swift
for try await event in capture.bind({ agent.stream(input) }) { … }
```

## Retrying a tool request

A tool throws ``RetryableToolError`` to say that running the same request again may succeed. ``ToolRetryPolicy`` grants that
for the tools it lists, up to `maxAttempts` attempts per request, the first included, so a budget of 2 permits one retry. By
default a listed tool must also declare ``ToolHints/readOnly``. `beforeTool`, the guardrails and `afterTool` run once per
request; each attempt is one entry into the tool body. A declined or exhausted retry answers the model exactly as before,
`FAIL: <message>`. Retry works the same with capture on or off. Every retryable failure records a decision
(``CaptureKind/toolRetry``), declines included, with the deciding middleware, the budget and a reason such as
`budgetExhausted`, `notListed` or `noPolicy`. Model retries (``CaptureKind/modelRetry``) and whole backend runs
(``CaptureKind/backendRetry``) are recorded separately.

## Identity and links

Event ids (``CaptureEventID``) are local to a capture. A provider's tool-call id is an attribute, never a join key: two requests
that reuse an id stay separate (finding `PROVIDER_ID_REUSED`), and a missing id is recorded as `unknown`. A link whose target is
unknown, such as the response behind a call a middleware injected, has a nil target. Provenance is per request: when `afterLLM`
changes one call of a response, only that request is `issuedBy` the transformation, and its unchanged siblings stay `issuedBy`
the provider's response. A CLI backend's tools are `issuedBy` a ``CaptureKind/providerResponded`` event when the stream names
the response (Claude Code's assistant message id); otherwise their issuer is unknown. ``CaptureWhy`` ends at a legitimate root,
at an unknown link, or at an evicted event, and says which.

Every model attempt `consumes` each tool result of the turn that it delivers: the next step's request, a retry of that request,
and later steps that still carry the result in their history. ``CaptureArtifact/consumers(of:)`` lists them all.

Nested agent turns record into their parent's capture and are `calledBy` the tool execution that started them. Captures that
run at the same time stay separate, even on one agent and one thread. A backend run carries its capture on `RunSpec.capture`.

## Cost

A response's usage belongs to that response (``CaptureUsage``), even when it requested several tools. A backend run's usage is
recorded on each attempt's end and, as the run's total, once on the end of its `BackendAgent` turn, so a turn's cost counts it
once. A count the provider did not report is nil, not zero (``Usage/reported``), and a total that misses some is `partial`. That
includes a model call that broke off and a backend's attempt that reported nothing: both may have cost tokens. Cached tokens are
part of input.
Times are monotonic nanoseconds. Parallel executions overlap, so never add their elapsed times.

## Safe by default

The artifact holds ids, kinds, links, attempt numbers, outcome and reason codes, counts, tokens, costs and times. Agent, tool,
model and guardrail names become aliases (`tool#1`) unless declared in ``CapturePrivacy/safeNames``. Threads always become
aliases. Prompts, text deltas, arguments, results, paths, raw errors and guardrail reasons are never kept, so neither the file,
``CaptureWhy/description``, ``CaptureFinding/description`` nor ``CaptureExpectationFailed/description`` can contain them. A
retry reason a middleware defines is exported as `custom` unless listed in ``CapturePrivacy/safeReasons``. ``CaptureLimits``
bounds events, links and strings; past the event limit nothing more is kept, not even aliases or per-turn bookkeeping for turns
that were not retained. Dropped evidence is counted, ``CaptureArtifact/evidence(turn:)`` reports it, and finding
`CAPTURE_INCOMPLETE` flags it. ``CaptureSession/finalize()`` freezes the artifact, so a record that arrives later is counted in
``CaptureSession/late`` and not in the artifact, which reports the turn that was still running as `unended`. A finished
standalone backend run counts as evidence like a turn. A JSON Lines file announces its number of event lines, so a truncated
file fails with ``CaptureArtifact/DecodingError/truncated(expected:found:)``. A newer format version fails to decode with
``CaptureArtifact/DecodingError/unsupportedFormat(found:supported:)``. Unknown kinds and relations are kept and listed in
``CaptureArtifact/unfamiliar``.

## Regression tests

``CaptureExpectations`` asserts on a saved capture in any test framework. Each check throws ``CaptureExpectationFailed``,
whose description names the constraint, the observed count, the events involved and the causal path:

```
expectation violated: executions of request e4 == 2
  observed: 1 execution [e6]
  path: e6 tool.started ← attemptOf e4 tool.requested ← issuedBy e3 model.responded ← respondsTo e2 model.requested ← partOf e1 turn.started (root)
```

The checks never pass for lack of evidence. The context requires the capture's scenario label and exactly one top-level turn
(or a selected one), so an empty capture or another run's capture fails. Requests are selected by structure
(``CaptureExpectations/toolRequest(step:position:)``), never by tool name, and a request from another turn is refused. An
absence or an upper bound (``CaptureExpectations/noFinding(_:)``, ``CaptureExpectations/executions(of:_:)``,
``CaptureExpectations/blocked(_:)``, ``CaptureExpectations/retryBudget(of:maxAttempts:)``) over dropped, late, open, unended or
missing evidence (a saved file that links to an event it does not hold) fails with
``CaptureExpectationFailed/Reason/insufficientEvidence``. A retry budget counts the first attempt, so `maxAttempts: 2` permits
one retry.

This complete test captures a run, saves and decodes the file, asks why A's second attempt ran, and asserts the behaviour. It
uses plain imports and is part of the package's consumer tests (`Tests/Consumer`):

```swift
import SwilChainAgents
import SwilChainCore
import XCTest

/// `read_build_log`: CompileSwift's log is busy the first time it is read; every other read succeeds.
struct BuildLog: Tool {
    actor Reads {
        var counts: [String: Int] = [:]
        func enter(_ step: String) -> Int { counts[step, default: 0] += 1; return counts[step]! }
    }
    let reads = Reads()
    let name = "read_build_log", description = "Reads one build step's log."
    var params: [ToolParam] { [ToolParam(name: "step", type: "string")] }
    var inputSchema: JSONSchema { .object(params) }
    var hints: ToolHints { ToolHints(readOnly: true) }
    func call(_ args: JSON) async throws -> String {
        let step = args["step"].s
        if await reads.enter(step) == 1, step == "CompileSwift" { throw RetryableToolError("log busy") }
        return "OK: \(step)"
    }
}

final class BuildLogRetryTests: XCTestCase {
    func testRequestARetriedOnceAndSucceeded() async throws {
        // One response asks for two logs with the same tool; A's first read is busy and the policy permits one retry.
        let model = MockLLM([
            .toolCalls([ToolCall(id: "toolu_A", name: "read_build_log", arguments: ["step": "CompileSwift"]),
                        ToolCall(id: "toolu_B", name: "read_build_log", arguments: ["step": "Ld"])]),
            .text("CompileSwift recovered after one retry; Ld linked."),
        ], usage: Usage(input: 120, cached: 20, output: 30, costUsd: 0.0012))
        let agent = ToolAgent(name: "builder", llm: model, tools: [BuildLog()],
                              middleware: [ToolRetryPolicy(tools: ["read_build_log"], maxAttempts: 2)])

        // Capture the turn.
        let capture = CaptureSession(scenario: "build-log", privacy: CapturePrivacy(safeNames: ["builder", "read_build_log"]))
        _ = try await capture.run { try await agent.respond(AgentInput(text: "Why did the build fail?", thread: "ci")) }

        // Save the artifact and read it back.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("build-log-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try capture.finalize().jsonData().write(to: url)
        let saved = try CaptureArtifact.decode(Data(contentsOf: url))

        // Select A and B by structure (step 1, positions 0 and 1) and assert the behaviour first; a failure names the
        // constraint, the observed count, the event ids and the causal path.
        let expect = try CaptureExpectations(saved, scenario: "build-log")
        let a = try expect.toolRequest(step: 1, position: 0), b = try expect.toolRequest(step: 1, position: 1)
        try expect.executions(of: a, 2)
        try expect.retryBudget(of: a, maxAttempts: 2)       // the first attempt counts: one retry
        try expect.result(of: a, .ok)
        try expect.executions(of: b, 1)
        try expect.noFinding(.toolFailed)

        // Ask why A's second attempt ran.
        let second = try XCTUnwrap(saved.executions(of: a.id).dropFirst().first, "A has no second attempt")
        let why = saved.why(second.id)
        print(why.chain.map(\.kind.rawValue).joined(separator: " ← "))
        // tool.retry ← tool.ended ← tool.started ← tool.requested ← model.responded ← model.requested ← turn.started
        XCTAssertEqual(why.chain.map(\.kind), [.toolRetry, .toolEnded, .toolStarted, .toolRequested, .modelResponded, .modelRequested, .turnStarted])
        XCTAssertEqual(why.chain.dropFirst(3).first?.event, a.id)   // the retry belongs to request A, not to B
    }
}
```

Run it from the repository root:

```
SWILCHAIN_PATH=$PWD swift test --package-path Tests/Consumer --filter BuildLogRetryTests
```

Expected output, among the build lines:

```
tool.retry ← tool.ended ← tool.started ← tool.requested ← model.responded ← model.requested ← turn.started
Test Case '-[ConsumerTests.BuildLogRetryTests testRequestARetriedOnceAndSucceeded]' passed (… seconds).
	 Executed 1 test, with 0 failures (0 unexpected) in … seconds
```

## Findings

``CaptureArtifact/findings`` derives problems from the events. Each finding has a stable code, a severity, the subject event,
the enclosing turn and agent, and safe evidence. ``CaptureFinding/catalogue`` lists them. A failure that a retry recovered is
ordinary timeline data, so a run that recovers produces no findings.

## Topics

### Capturing

- ``CaptureSession``
- ``CaptureScope``
- ``CapturePrivacy``
- ``CaptureLimits``

### The artifact

- ``CaptureArtifact``
- ``CaptureEvent``
- ``CaptureEventID``
- ``CaptureKind``
- ``CaptureRelation``
- ``CaptureLink``
- ``CaptureCode``
- ``CaptureCodeValue``
- ``CaptureUsage``

### Questions

- ``CaptureWhy``
- ``CaptureCost``
- ``CaptureTotals``
- ``CaptureEvidence``
- ``CaptureFinding``
- ``CaptureQueryError``

### Regression tests

- ``CaptureExpectations``
- ``CaptureExpectationFailed``

### Tool retry

- ``RetryableToolError``
- ``ToolRetryPolicy``
- ``ToolRetryDecision``
- ``ToolFailure``
