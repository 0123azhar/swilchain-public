# ``SwilChainCore``

Build Swift agents from interchangeable model, tool, retrieval, memory and tracing components.

## Overview

Start with <doc:BuildingAnAgent> to choose a library and make a model call. Core defines the values that cross component boundaries. For example, an ``LLM`` receives a ``CompletionRequest`` containing messages and tool descriptions. It returns a ``Completion`` containing text, tool calls or both. The agent decides how to act on those calls.

## Topics

### Getting started

- <doc:BuildingAnAgent>

### Chat and model output

- ``LLM``
- ``CompletionRequest``
- ``Message``
- ``Completion``
- ``CompletionEvent``
- ``OutputModel``

### Tools

- ``Tool``
- ``FunctionTool``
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
- ``Auditor``
- ``Redactor``
