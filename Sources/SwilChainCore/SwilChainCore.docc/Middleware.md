# Middleware, retries and cancellation

Run your own code around every model call and tool call, retry failed model calls, and stop a turn cleanly.

## Overview

An ``AgentMiddleware`` has six hooks, and each defaults to changing nothing:

| Hook | Runs | Returns |
| --- | --- | --- |
| ``AgentMiddleware/beforeLLM(_:context:)`` | before each model call | the request to send |
| ``AgentMiddleware/afterLLM(_:context:)`` | after each model call | the completion the agent acts on |
| ``AgentMiddleware/beforeTool(_:context:)`` | before each tool call | the call to run (the model's id is kept) |
| ``AgentMiddleware/afterTool(_:result:context:)`` | after each tool call | the answer the model reads |
| ``AgentMiddleware/onError(_:attempt:context:)`` | when a model call throws | ``ErrorRecovery/fail`` or ``ErrorRecovery/retry(after:)`` |
| ``AgentMiddleware/onToolFailure(_:context:)`` | when a tool throws ``RetryableToolError`` | ``ToolRetryDecision/pass``, a retry or a decline |

List middleware in an ``AgentBuilder`` block, or pass `ToolAgent(middleware:)`. Hooks run in the order listed, and each sees
what the one before it returned. Guardrails run after middleware on tool calls and answers, so a guardrail always has the last
word. A hook that throws fails the turn.

```swift
let agent = try await ToolAgent(name: "helper", llm: claude) {
    Instructions("Answer briefly.")
    RetryPolicy(maxAttempts: 4)                 // retry transient model failures with backoff
    LoggingMiddleware()                         // model calls, tool calls and failures to the unified log
    Hooks(beforeLLM: { request, _ in
        var request = request
        request.maxTokens = 1024
        return request
    }, afterTool: { call, result, context in
        metrics.record(tool: call.name, agent: context.agent, ok: result.hasPrefix("OK:"))
        return result
    })
}
```

``Hooks`` turns closures into middleware. To keep state across calls, such as a cache or a counter, write a type that conforms to
``AgentMiddleware``.

### Retries

When a model call throws, the agent tells every middleware, in order, and the first answer other than ``ErrorRecovery/fail``
decides. ``RetryPolicy`` retries the errors that ``RetryPolicy/isTransient(_:)`` accepts: dropped connections, broken streams
and HTTP 408, 409, 429 and 5xx. It waits `initialDelay` before the first retry and twice as long before each later one, up to
`maxDelay`, and gives up after `maxAttempts` calls. Pass `retryIf:` to choose the errors yourself. Each attempt is its own `llm`
span, so a trace shows the failed ones. A streamed call that is retried streams again from the start, after `.step` reports
the same step again, so a display can drop the text that the failed attempt sent.

A tool request is retried only when its tool throws ``RetryableToolError`` and a middleware's
``AgentMiddleware/onToolFailure(_:context:)`` grants it. ``ToolRetryPolicy`` does so for the tools it lists, up to `maxAttempts`
attempts per request (the first included), and by default only for tools that declare ``ToolHints/readOnly``. List several
policies to give different tools different budgets. `beforeTool`, the guardrails and `afterTool` run once per request, and each
attempt is its own `tool` span. Without a grant, or once the budget is used up, the model reads `FAIL: <message>` as before. See
<doc:Diagnostics> to see each decision.

### Errors

Errors are typed values that you can match:

- `GuardrailBlocked`: a guardrail blocked the input or the answer.
- `StepLimitExceeded` (SwilChainAgents): the turn was still calling tools after `maxSteps` model calls.
- ``SwilError``: transport failures (`.transport`), invalid values (`.value`) and runtime failures (`.runtime`).
- `CancellationError`: the turn was cancelled.

A tool that fails does not throw. Its `FAIL: …` answer goes back to the model, which can change course.

### Cancellation

Cancelling the task that runs a turn, or stopping iteration of `agent.stream(_:)`, ends the turn with `CancellationError`. The
agent checks for cancellation before each model call and each tool call, and before it records the answer, so a model that
answers after the cancellation neither completes the turn nor starts its tools. A retry wait ends at once, and a cancelled turn
is never retried, so `onError` never sees a cancellation. HTTP models cancel their request, and a `BackendAgent` ends its CLI. A
synchronous tool that has already started runs to the end, because it runs on a dispatch queue outside the task.

A stream's turn runs in its own task, so it can still be unwinding (a synchronous tool finishing) after the consumer stops.
A consumer whose own task is cancelled sees its stream end without `.done` and without an error. The `.step` event is
reported before the model is called, so a turn cancelled at a step may never call the model.

## Topics

### Middleware

- ``AgentMiddleware``
- ``Hooks``
- ``RetryPolicy``
- ``LoggingMiddleware``
- ``ErrorRecovery``
- ``ToolRetryPolicy``
