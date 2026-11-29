# ``SwilChainTrace``

Record what agents do: in SQLite, in the unified log and Instruments, or in any OpenTelemetry backend.

## Overview

An agent records spans through a `Tracer`. `ToolAgent` records each turn (kind `agent`), each model call (`llm`, with the model,
token usage and cost) and each tool call (`tool`). Spans nest: model and tool calls sit under their turn, and a sub-agent's turn
sits under the tool call that started it. Pick a tracer with the `Tracing` component:

```swift
let agent = try await ToolAgent(name: "researcher", llm: claude) {
    Instructions("Cite sources as [n].")
    Tracing(OpenTelemetryTracer(serviceName: "research-assistant"))
}
```

| Tracer | Records to |
| --- | --- |
| ``SQLiteTracer`` | a `spans` table, with ``SQLiteTracer/tree(run:)`` for a readable run tree |
| ``OSLogTracer`` | the unified log, and signpost intervals on Instruments' os_signpost track |
| ``OpenTelemetryTracer`` | an OTLP/HTTP collector (Jaeger, Tempo, Honeycomb, Datadog, …) |

### OpenTelemetry

``OpenTelemetryTracer`` posts OTLP/JSON to `http://localhost:4318/v1/traces` by default. Pass `endpoint:` and `headers:` for a
hosted collector. Each turn is one trace. Spans carry the OpenTelemetry GenAI attributes: `gen_ai.operation.name`, the agent,
tool, provider and model names, and token usage. Spans are sent in batches. The queue of waiting spans is bounded, and
``OpenTelemetryTracer/dropped`` counts spans that were lost. Call ``OpenTelemetryTracer/flush()`` before the process exits.

To try it locally, run a collector with a UI, then open http://localhost:16686:

```sh
docker run --rm -p 4318:4318 -p 16686:16686 jaegertracing/all-in-one
```

To record to more than one place, write a `Tracer` that forwards each call to the tracers you choose.

## Topics

### Tracers

- ``SQLiteTracer``
- ``OSLogTracer``
- ``OpenTelemetryTracer``
