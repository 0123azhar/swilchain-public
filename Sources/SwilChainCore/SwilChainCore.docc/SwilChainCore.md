# ``SwilChainCore``

Build Swift agents from interchangeable model, tool, retrieval, memory and tracing components.

## Overview

Start with <doc:BuildingAnAgent> to choose a library and make a model call, then <doc:DeclarativeAgents> to compose an agent from components. <doc:Middleware> hooks into every model and tool call, <doc:TypedTools> derives a tool's schema from a Swift type, and <doc:TestingAgents> runs agents against a scripted model, and <doc:Diagnostics> captures a run to explain its events and costs. Core defines the values that cross component boundaries. For example, an ``LLM`` receives a ``CompletionRequest`` containing messages and tool descriptions. It returns a ``Completion`` containing text, tool calls or both. The agent decides how to act on those calls.

## Topics

### Getting started

- <doc:BuildingAnAgent>
- <doc:DeclarativeAgents>
- <doc:Middleware>
- <doc:TypedTools>
- <doc:TestingAgents>
- <doc:Diagnostics>

### Declarative agents

- ``AgentBuilder``
- ``AgentComponent``
- ``AgentComponents``
- ``AgentConfiguration``
- ``Instructions``
- ``ModelSettings``
- ``Limits``
- ``Retrieval``
- ``Recall``
- ``History``
- ``Tracing``
- ``AgentContext``

### Guardrails

- ``Guardrail``
- ``GuardrailCheck``
- ``GuardrailStage``
- ``GuardrailVerdict``
- ``GuardrailBlocked``
- ``FunctionGuardrail``
- ``RedactingGuardrail``

### Middleware

- ``AgentMiddleware``
- ``Hooks``
- ``RetryPolicy``
- ``LoggingMiddleware``
- ``ErrorRecovery``
- ``ToolRetryPolicy``
- ``ToolRetryDecision``
- ``ToolFailure``
- ``RetryableToolError``

### Chat and model output

- ``LLM``
- ``CompletionRequest``
- ``Message``
- ``Completion``
- ``CompletionEvent``
- ``OutputModel``

### Testing

- ``MockLLM``

### Diagnostics

- <doc:Diagnostics>
- ``CaptureSession``
- ``CaptureArtifact``

### Tools

- ``Tool``
- ``FunctionTool``
- ``TypedTool``
- ``ToolArguments``
- ``ArgumentInfo``
- ``ToolParam``
- ``JSONSchema``
- ``ToolDispatch``

### Knowledge and conversations

- ``Retriever``
- ``DocumentIndex``
- ``RetrievalQuery``
- ``Embedder``
- ``Memory``
- ``ConversationMemory``

### Persistence and observability

- ``KeyValueStore``
- ``Checkpointer``
- ``Tracer``
- ``SpanContext``
- ``NoopTracer``
- ``SwilError``
- ``Auditor``
- ``Redactor``
