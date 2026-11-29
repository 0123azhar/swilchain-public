# Testing agents

Drive an agent through tool calls, failures and streaming with a scripted model.

## Overview

``MockLLM`` answers each call with the next scripted ``MockLLM/Reply`` and records every request. A test can check what the agent
did and what it sent the model, without network access or a provider key:

```swift
func testCalculatorUsesItsTool() async throws {
    let model = MockLLM([.toolCall("add", ["a": 2, "b": 3]), .text("5")])
    let agent = ToolAgent(name: "calc", llm: model, tools: [add])

    let reply = try await agent.respond(AgentInput(text: "What is 2 + 3?", thread: "t"))

    XCTAssertEqual(reply.text, "5")
    XCTAssertEqual(reply.data?["tools"], ["add"])
    let requests = await model.requests
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests[1].messages.last?.role, .tool)       // the tool's answer reached the model
}
```

Script a failure with `.failure(error)` to test retries and error handling. Use `.respond { request in … }` when the answer
depends on what the agent sent. A tool call with no id gets `call_<n>_<i>`. A call past the end of the script throws, so a test
fails if the agent makes a call it did not expect. ``MockLLM/stream(_:)`` sends a text reply word by word, so streamed turns
(`agent.stream(_:)`) can be tested the same way.

The examples' tests run each example against a `MockLLM` or a small fixture model.

## Topics

### Test doubles

- ``MockLLM``
