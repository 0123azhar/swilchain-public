# Typed tools

Write a tool as a Swift function of a `Decodable` type. The JSON schema the model sees is derived from that type.

## Overview

Declare the arguments as a type that conforms to ``ToolArguments``, and give ``TypedTool`` a closure that takes it:

```swift
struct Forecast: ToolArguments {
    enum Units: String, Decodable, CaseIterable { case metric, imperial }
    var city: String
    var days: Int?
    var units: Units?
    static let argumentInfo: [String: ArgumentInfo] = [
        "city": .init("City name", maxLength: 80),
        "days": .init("Days ahead", range: 1...14),
    ]
}

let forecast = TypedTool(name: "forecast", description: "The weather for a city", hints: ToolHints(readOnly: true)) { (a: Forecast) in
    "OK: \(a.city) is sunny for \(a.days ?? 1) days"
}
```

The model is offered this schema:

```json
{"type": "object", "required": ["city"], "properties": {
  "city": {"type": "string", "description": "City name"},
  "days": {"type": "integer", "description": "Days ahead"},
  "units": {"type": "string", "enum": ["metric", "imperial"]}}}
```

An optional property is an optional argument. Strings, numbers, Booleans, `URL`, `UUID`, `Date` (ISO 8601), enums with raw
values that are `CaseIterable`, arrays and nested types all work. A nested type that also conforms to ``ToolArguments``
describes its own properties. Arguments are named by their coding keys, and ``ToolArguments/argumentInfo`` is keyed by the
same names, so a `CodingKeys` rename applies to both.

``ArgumentInfo`` adds what a type cannot say. A `description` is shown to the model. A `range` clamps an integer, and a
`maxLength` refuses longer text. Both bounds apply before the tool runs to the arguments of the tool's own `Arguments` type,
exactly as they do for a ``FunctionTool``'s ``ToolParam``. A nested type's `argumentInfo` supplies descriptions only. When
arguments do not decode, the tool answers with a `FAIL` message that names the field, such as
`FAIL: missing argument 'stops[0].place'`, `FAIL: budget: expected Double` or `FAIL: days: expected an integer` (for `2.5`),
and the model can correct its call. An integral number such as `2.0` decodes as an integer, and unknown keys are ignored.

`JSONSchema(for:)` derives the same schema from any `Decodable` type, for instance for a structured answer. An agent asks for one
in a middleware, and its reply is then the JSON as text:

```swift
struct Verdict: Decodable {
    var ship: Bool
    var reason: String?
}

let reviewer = try await ToolAgent(name: "reviewer", llm: model) {
    Hooks(beforeLLM: { request, _ in
        var request = request
        request.outputSchema = JSONSchema(for: Verdict.self)
        return request
    })
}
let reply = try await reviewer.respond(AgentInput(text: "Can this ship?", thread: "release"))
let verdict = try JSONDecoder().decode(Verdict.self, from: Data(reply.text.utf8))
```

### Why there is no macro

A `@Tool` macro would need swift-syntax, a package dependency that every client would have to build. SwilChain has no
dependencies. To derive the schema, the framework decodes a placeholder value with a probing `Decoder` that records each property
the type reads. It needs no code generation and works with any synthesized `Decodable` conformance.

## Topics

### Typed tools

- ``TypedTool``
- ``ToolArguments``
- ``ArgumentInfo``
