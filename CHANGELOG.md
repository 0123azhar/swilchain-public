# SwilChain changelog

## Unreleased

For iPhone and iPad apps, too.

### Added

- iOS 17 and later. All thirteen products build for iPhone and iPad, and their tests pass on an iPhone simulator. What starts other programs stays on
  the Mac, because iOS lets no app do that: in SwilChainTools the file, terminal and sandbox tools, in SwilChainMCP the servers that are started as a
  program (servers over HTTP work everywhere), in SwilChainBackends the way to reach a command line. `FoundationModelsLLM` needs iOS 26.
- `scripts/check.sh ios` runs the tests on an iPhone simulator that it makes and deletes again. `check.sh all` includes it.
- GitHub runs the checks for every pull request and for `main` (`.github/workflows/check.yml`), and `scripts/check.sh sample` builds the sample app.
- `.spi.yml` lets the Swift Package Index build and show the documentation of all thirteen libraries, once the package is listed there.

- `HTTPLLM.claude("claude-opus-5-6")` and `HTTPLLM.local("llama3.2")`: a hosted or a local model in one line.
- `Examples/Assistant.swiftpm`, an assistant for iPhone and iPad to open in Xcode: a tool, a memory and each step of the agent on the screen.
- `HTTPLLM` keeps the reasoning of a Claude model in a tool loop. The answer comes with `Message.provider`, the blocks as the provider sent them, and
  the next request gives them back unchanged, as Claude asks for. Other providers do not see them.
- Requests to Claude ask for prompt caching when there are tools or the conversation goes on, so an agent does not pay the full price for its
  instructions and its history in each round.
- `Message.isError` says that a tool failed. Claude gets it as `is_error`, and `ToolAgent` sets it for a result that begins with `FAIL:`.

### Changed

- The results of all tools that one answer called go back to Claude in one message. With one message for each, the model learns to call them one after
  the other.
- A tool that must be called is asked for in an instruction where a Claude model refuses to be forced (`tool_choice` `any` and `tool`).
- Temperature is left out for the Claude models that refuse it, and an answer may be as long as 64,000 tokens from Claude 4.5 on, unless you set a limit.
- The error of a completion says what the provider said, for instance `Completion HTTP 429: rate_limit_error: … (retry after 20 s)`. For 401 and 403,
  and where the text holds the key, only the kind of the error is named.
- `RetryPolicy` waits as long as the provider asks, up to a minute, and gives up at once when it asks for more or when a spending limit is reached.
- `Blackboard` computes the hash of a file by itself where there is no Git. It is the hash that Git gives, so notes from a Mac stay valid.

### Fixed

- `ToolAgent(name:llm:) { … }` and `AgentConfiguration.build` can be called on the main actor in the Swift 6 language mode. The closure runs where the caller
  is, so the tools of an app's view model can be listed right there. Until now the compiler refused it: "sending value of non-Sendable type".
  Calls stay as they are. Both have a new parameter `isolation`, so code that names them as functions (`ToolAgent.init(name:llm:queue:_:)`) has to add it.
- A request with reasoning that the provider refuses, for instance after the history was shortened, is sent once more without the reasoning.
- An answer that Claude refused to finish no longer runs the tool calls that it had begun.

## 0.4.8

A tool server ends with the client that started it.

### Added

- `MCPClient.close()` ends the stdio server that the client started. `reset()` only forgets what was listed.

### Fixed

- A stdio server went on until the host ended when its `MCPClient` was released, for instance one process for each check of a connection. It ends with
  its client now. Tools from `remoteTools` hold their client, so a server that is in use stays.

## 0.4.7

An extra tool server can need a secret, and the secret stays out of the command line.

### Added

- A further tool server can need a secret. `BackendHost.extraMCPServers()` takes `headersFrom` for an HTTP server and `envFrom` for a stdio server:
  names of environment variables that the host gives to the CLI. Claude Code, Codex and Gemini CLI put the values in when they start the server, so
  no secret stands in their arguments, which every process can read. A value in place of a name is refused before the CLI starts.

### Changed

- `scripts/check.sh all --if-new` does not repeat the checks for committed files that passed on this Mac with the same Xcode. `release.sh`
  uses it, so a merge and the release after it need one run.

## 0.4.6

Long builds and test runs that Codex starts keep their results.

### Fixed

- Codex gave up on a tool of the host after 5 minutes, its own default, while the tool went on: a long build or test run ended as "timed out
  awaiting tools/call" and its result was lost. A call of the host's own server may now take as long as the run it belongs to
  (`RunSpec.timeoutS`). Extra servers keep the limit of Codex.

## 0.4.5

Agents find their way in the code for a fraction of the tokens. In one long session on two Swift repositories, reading files to find
a function was the largest single cost.

### Added

- `file_outline`, one of `AgentFiles.tools`: a file's declarations with their lines, a folder's files with their types, or with `symbol`
  the source of that one declaration and its comment. It reads Swift, JavaScript, TypeScript, Python, GDScript and Markdown without
  a compiler. On 210 Swift files it finds the same 5,875 declarations as the Swift compiler, and its outline is an eighth of
  their size. A registry made of `AgentFiles.tools` now begins with this tool: a test that compares the whole list of names needs it too.
- `AGENTS.md`, the way into this repository for an AI agent.

## 0.4.4

Hangs, repeated work and lost output around the programs that SwilChain starts. Each fix has a test that fails on 0.4.3.

### Fixed

Agents

- A `CodexBackend` turn that lost its connection and got it back is a success. Codex reports each lost connection as an error
  and connects again by itself. The finished turn counted as failed, and `RetryingBackend` ran it once more, with its edits and
  its tokens.
- A `CodexBackend` error begins with what ended the turn. After several lost connections that part was cut off, so a usage limit
  was not recognised as one.
- A CLI backend's turn ends when the CLI does, 5 seconds later at most. When the CLI had left a program running in the
  background, such as a server, the finished turn waited for its whole time and then failed with "timeout". The program runs on:
  one that wrote to its errors was ended once nobody read them any more.

Tools and retrieval

- Commands no longer hang when 64 or more of them run at once from the shared thread pool. None of them went on, and their
  timeouts did not end them either.
- What a command wrote is kept when it leaves a program running that holds its output open. The result was empty after 5
  seconds.
- An MCP request ends at its timeout also when the server has stopped reading. A request over 64 KB waited for as long as that
  server ran, and so did every other request to it. The server is then stopped, and the next request starts a new one.
- A stopped MCP server ends within 5 seconds, together with what it started. One that did not listen to SIGTERM, or that ran
  behind a wrapper such as `npx`, ran on.
- A long line from a CLI or an MCP server takes time in proportion to its length. An answer of 5 MB, such as an image, took 3
  seconds and one of 20 MB 46 seconds; they now take 0.05 and 0.2.

## 0.4.3

More promises of the documentation that the code did not keep. Each fix has a test that fails on 0.4.2.

### Fixed

Agents

- A `Blackboard` note about a folder, or about a file that cannot be read, no longer costs all the others. None was stored, and
  none was handed on.
- A `ClaudeCodeBackend` run that the CLI ended early (`error_max_turns`, `error_during_execution`) has failed. It counted as a run
  that answered with an empty text.
- `HTTPLLM` keeps what a stream said before. A `null` in Anthropic's last usage report turned the input into zero tokens without
  a cost, and an empty tool call id in a later piece, which some OpenAI-compatible servers send, failed the turn.
- The `data` of an `AgentInput` reaches every agent. `BackendAgent` and `A2AServer` left it out and answered as if it had not been
  given. An A2A message with a file is refused, because no agent would see the file.
- `A2ARemoteAgent` keeps the conversation of each thread. It forgot all of them when the 101st began.
- `A2AServer` lists tasks from the time asked also when it is given with fractions of a second, and refuses one that is no time. It
  ignored both and listed every task.

Safety

- `Redactor.standard`, and with it `RedactingGuardrail`, the terminal, the web tools and the traces, hides a private key to its
  end and a bearer token with "+", "/", "~" or "=" in it as a whole. It hid the first line of a key and left the key itself. It
  also knows GitHub's fine-grained tokens and Google's API keys.
- `file_search` stays in the workspace whatever its glob says. When the workspace is a folder inside a repository, the glob
  `../../*.txt` read the files around it.
- The file tools leave every `.git` alone, also the one of a repository inside the workspace. Its hooks could be written, and in a
  folder without git a search read its `config`, which can hold a token.
- The terminal hides a secret also when it goes on in the next row of the screen, which is 200 columns wide, and when its first
  line is among those that a reply leaves out. The rest of a long token, or the end of a private key, was shown.

Tools and retrieval

- `file_read` and `file_search` say how much of a long line they left out. A line over 400 characters, or 260 in a search, just
  ended, and the model took what it saw for all of it.
- `file_search` finds what its `path` and `glob` name. In a folder without git, a glob with a folder in it, such as the
  `App/**/*View.swift` of the tool's own description, matched nothing. In a repository, the path "app/[id]" was searched as
  "app/i" and "app/d". It and `file_list` now read a glob the same way, from the workspace or from `path`, and a path that does not
  exist is a `FAIL`, not "no matches".
- A document that a filter excludes when it is ingested again leaves the index. Its earlier text stayed and was found.
- `WebDocumentLoader` loads a page of developer.apple.com whose address has a "#" or a "?" in it.
- An MCP server's error without a message is a failure. The tool call was an "OK" with nothing in it.
- `WebDocumentLoader` reads a page to its end. A "<" in a script, as in `if (a < b)`, hid everything after it, so that most of the
  page was missing or the page had "no readable text". What a page has commented out stays out.

## 0.4.2

This release keeps promises that the documentation already made. Each fix has a test that fails on 0.4.1.

### Fixed

Agents

- `ToolAgent` no longer passes off a failed reply as an answer. A refusal, and a reply that a token limit ended before it said
  anything or inside its tool calls, throws and leaves the history as it was. Such a turn used to answer with an empty text,
  or to run a tool that the model had not finished asking for. An answer that was cut off says so in `data["stopped"]`, and an
  agent that asked for it reads that it is not complete. An `afterLLM` hook can still answer in the place of a refusal.
- A long conversation keeps working with Anthropic, which refuses blank messages and a conversation that opens with an answer. An
  empty reply is no longer sent along, and an answer that a history limit left in front, or a greeting, follows a message
  "…". A blank question throws.
- After a turn with `fresh`, later turns continue from that turn. They used to return to the old topic. A turn that brings only
  data is remembered as JSON.
- Structured answers work with Anthropic and OpenAI. The schema that `JSONSchema(for:)` derives is sent in the form that they
  enforce (both refuse it otherwise), and the agent's text is the JSON. It used to be empty. Dictionaries have no such form.
- The model reads the whole answer of an MCP tool, a sub-agent or a remote agent. It was cut after 20 lines, or 200 characters
  for an error, before the agent's own limit (`Settings.toolResultChars`) applied. A result over that limit now ends in a line
  that says so.
- The text files that an MCP tool embeds in its answer reach the model. They were dropped, so a server that returns a file that
  way seemed to return nothing. An image, a binary file or a link is named in one line.
- A remote A2A agent may answer with a message instead of a task, ask something back, and reply with data and files. A question
  (`input-required`) ends the wait. The next message of an `A2ARemoteAgent` in that thread goes to the task that asked, and an
  `A2ARemoteTool` names the `context_id` and the `task_id` to answer with. An agent card in any language gives a tool name that
  model providers accept.

Safety

- File tools refuse a path that leaves the workspace through a link to something that does not exist yet, through one that hides
  where it leads, or in a long chain of links. A zero byte in a search pattern is an error. It used to end the app.
- Input guardrails also check `AgentInput.data`, and guardrails read tool arguments with their letters as they are. A rule for
  "Jürgen" never matched, because the text said `J\u00fcrgen`.
- Cancelling a `BackendAgent` turn, or a backend's `run`, ends the CLI and everything that it started, also what a tool left in the
  background and what does not listen. The CLI used to run on and edit files. A turn that waits for the one before it ends at
  once and never starts.

Diagnostics

- A captured turn whose model call broke off, or whose backend run reported no usage, is `partial`, and a count that nobody
  reported is unknown. It used to be 0. A run whose first attempt reported nothing is `partial` too. A backend's cached tokens are
  part of the captured input, as documented, and a capture reports an opaque boundary for a remote agent.
- `why(_:)` still explains a retried model call after more than 126 tool results. The link to the retry was the one that the
  link limit dropped.

Tools and retrieval

- Programs get their arguments byte by byte. Foundation splits a letter such as "ö" in two and a Korean syllable into its
  letters, so `file_search` found nothing for them, and prompts and paths arrived in another spelling. This covers up to about
  200 KB of such letters in one command.
- `file_search` shows a file name with letters outside ASCII as it is, so that `file_read` finds it. The file tools leave out
  what git ignores also when the workspace is a folder inside a repository, unless git would ignore a new file there or the
  folder holds another repository. An error of git is a `FAIL`, not an empty list. `Workspace(root:)` takes a folder that is
  given through a link.
- Keyword retrieval finds words of any script. It knew ASCII letters only, so "Öffnungszeiten" or "доставки" found nothing.
  Stale and expired documents no longer use up the places of current ones.
- `TypedTool` names the field of a wrong date, as it does for every other argument.

### Changed

- `HTTPLLM` asks Anthropic for up to 16,000 tokens when a request sets no `maxTokens`. It used to ask for 4,096, which the
  model's thinking can use up alone.
- `HTTPLLM` reads the finish reasons `eos` and `eos_token`, which Together and Hugging Face send, as `StopReason.endTurn`.

## 0.4.1

### Fixed

- SwilChainAgents builds again with older Swift 6 toolchains. In 0.4.0, Swift 6.1.2 (Xcode 16.4) crashed compiling
  `BackendAgent`, and Swift 6.3.3 (Xcode 26.6) never finished compiling the module. The backend run is now compiled apart from
  its capture bookkeeping. The API, the recorded events and their order are unchanged.
- Commands in an `AgentTerm` session start with default signal handling. They used to inherit the signals their host ignores, so
  ctrl-c did nothing when the host was a script's background job, and pipelines such as `yes | head -1` reported a broken pipe.
- A ctrl-c sent right after a terminal command starts now interrupts it. The launch returned before the command had claimed its
  terminal, so an interrupt sent within that first moment reached nobody and the command ran on.
- `AgentTerm.stop` (`term_stop`) ends a command that closed its terminal and ran on. It answered "stopped" while the command lived.
- `MCPClient` survives a stdio server that stops reading. The write after `initialize` raised an exception that Swift cannot
  catch, and the host ended. Now the request throws "<label>'s MCP server stopped", and the next request starts a new server. That
  also holds for a server that closes its input or output later and runs on: every later request used to fail.
- `MCPToolServer.serve()` returns when its client has gone. In a host that ignores SIGPIPE, which every host does once it has run a
  command through the framework, the next reply raised the same kind of exception.
- `WebTools.fetch` (`web_fetch`) refuses local and private addresses however they are written: numeric forms such as
  `http://0x7f.1/`, names that resolve to a local address, and redirects that lead to one.
- A broken or hostile page can no longer hold up `web_fetch`. Text extraction takes time in proportion to the page (100 KB of
  unclosed tags took 23 seconds, a page at the size limit hours), and the built-in download ends after 3 MB or 25 seconds, name
  lookups included.
- `web_fetch` answers `FAIL: the page is not text` for a PDF or an image instead of its raw bytes. It decodes `&amp;lt;` to `&lt;`
  every time, and a page over 3 MB keeps its text when the limit falls inside a character.
- `WebDocumentLoader` loads only what an approved domain serves. It followed redirects to other sites, read `file://` URLs from
  disk and indexed HTTP error pages as documents. Its built-in download now also ends after 2 MB or 30 seconds.
- Several `ToolRetryPolicy` values work side by side, so different tools can have different budgets. The first one used to decide
  for every tool, also for those it does not list.
- The documentation lists all six middleware hooks and says where records that arrive after `finalize()` are counted.

### Changed

- The checks run on the maintainer's Mac; the GitHub Actions workflows are gone. `scripts/check.sh all` is the gate for `main`, and
  `scripts/release.sh` tags a version only after that gate passed for its commit. 0.4.0 was merged and tagged before its checks
  finished. The hosted checks last ran on 2026-12-22, with the first three fixes above: the package built with Swift 6.0, 6.1.2,
  6.3.3 and 6.4, and every test passed with 6.0, 6.1.2 and 6.4. The later fixes were built and tested with Swift 6.4 only.

## 0.4.0

### Added

- Run capture (SwilChainCore): `CaptureSession` records agent turns started in `run(_:)`, or in a stream created in `bind(_:)`,
  as typed events with typed causal links. It covers turns, model attempts and responses, logical tool requests, entries into
  the tool body, retry decisions, guardrail blocks, middleware transformations, results and their consumption by the next model
  call. `snapshot()` is consistent while the capture runs, and `finalize()` freezes it once. A `CaptureArtifact` is versioned
  JSON (`formatVersion` 1, explicit units) with `jsonData()`, `jsonl()` and `decode`. It answers `why(_:)` (immediate causes, the
  primary chain to a root, an unknown link or an evicted event, and the full ancestry), `successors(of:)`, `cost(_:)`, `totals`,
  `evidence(turn:)` and `findings`. Selectors throw `CaptureQueryError.ambiguous` instead of guessing. Nested agent turns join
  their parent's capture (`calledBy` the tool execution). Overlapping captures stay separate, even on one agent and thread.
- Safe by default: agent, tool, model and guardrail names are capture-local aliases unless listed in
  `CapturePrivacy.safeNames`, and threads always are. Provider call ids are aliases unless `verbatimProviderIds`. Prompts,
  deltas, arguments, results, paths, raw errors and guardrail reasons are never kept. `CaptureLimits` bounds events, links and
  strings. Dropped and late evidence is counted and reported as `CAPTURE_INCOMPLETE`.
- Findings with stable codes: `TOOL_FAILED`, `TOOL_RETRY_EXHAUSTED`, `TOOL_BLOCKED`, `TOOL_RESULT_WITHHELD`,
  `PROVIDER_LINK_UNKNOWN`, `PROVIDER_ID_REUSED`, `OPAQUE_BOUNDARY` and `CAPTURE_INCOMPLETE` (`CaptureFinding.catalogue`).
- Tool retry, independent of capture: a tool throws `RetryableToolError`, and `ToolRetryPolicy(tools:maxAttempts:delay:requireReadOnly:)`
  grants a retry of the same request for the tools it lists. `maxAttempts` counts the first attempt, and by default a tool must
  declare `readOnly`. New `AgentMiddleware.onToolFailure(_:context:)` hook, defaulting to `.pass`. `beforeTool`, the guardrails
  and `afterTool` run once per request, and each attempt has its own `tool` span. Without a grant, the model reads the same
  `FAIL: <message>` as before.
- `Usage.reported` (which counts the provider reported; default `.all`) and `Usage.costSource` (`provider` or `estimate`).
  The HTTP adapters set both. `FoundationModelsLLM` reports no counts (`reported = []`), so captured usage shows them as
  unavailable rather than zero.
- Backend path: `RunSpec.capture` (not stored or replayed) lets `RetryingBackend` record each whole-run attempt, its usage and
  the decision to repeat it (`backend.retry`, distinct from model and tool retries). The Claude Code, Codex and Gemini adapters
  record the provider's tool calls, paired by the provider's tool id. Claude Code's tools are `issuedBy` a `provider.responded`
  event for the assistant message that requested them; Codex and Gemini name no response, so their issuer stays unknown.
  `BackendAgent` records its turn, an opaque boundary and the run's reported usage once, on the turn's end, so a turn's cost
  includes it. A backend run's records belong to the enclosing turn (`CaptureScope.turn`). A finished standalone backend run
  counts as evidence like a turn.
- Expectations over a saved capture (SwilChainCore): `CaptureExpectations(artifact, scenario:turn:)` selects a request by
  structure (`toolRequest(step:position:)`) and checks `executions(of:_:)`, `retryBudget(of:maxAttempts:)` (the first attempt
  counts), `blocked(_:)`, `result(of:_:)`, `noFinding(_:)` and `finding(_:)`. A failure throws `CaptureExpectationFailed` with the
  constraint, observed count, event ids and causal path. Absences and upper bounds over dropped, late, open or unended evidence
  fail as `insufficientEvidence`; another scenario, an empty capture or a request from another turn fail as `notApplicable`.
- Every model attempt records `consumes` for each tool result of the turn it delivers (the next step, its retries and later
  steps), so `consumers(of:)` matches the requests actually sent. Default `CaptureLimits.maxLinks` is 128.
- Per-request provenance: when `afterLLM` changes one call of a response, only that request is `issuedBy` the transformation.
  Each middleware that changes a completion records its own `completion.transformed`, which `transforms` the previous version,
  and a changed call names the middleware that changed it.
- Evidence checks detect a saved artifact that links to an event it does not hold: `evidence(turn:)` reports the gap `missing`,
  the event gets a `CAPTURE_INCOMPLETE` finding, and absences over it fail as `insufficientEvidence`. `blocked(_:)` and
  `toolRequest(step:position:)` over incomplete evidence also fail as `insufficientEvidence` rather than `violated` or
  `notApplicable`.
- `CaptureExpectations` over a standalone backend run includes only the findings linked to that run.
- Claude Code's adapter marks a usage count the provider did not report, so captured usage shows it as unavailable rather
  than zero. `RunResult.usage` keeps its stored shape (every key, 0 when unreported), so stored steps and Studio's
  `backend.claude` contract fixture are unchanged.
- `CapturePrivacy.safeReasons`: a caller-defined `ToolRetryDecision.Reason` is exported as `custom` unless listed
  (`ToolRetryDecision.Reason.builtIn` are always exported).
- Capture bookkeeping stays bounded past `maxEvents`: per-turn drop counts are kept only for retained turns, and a dropped event
  creates no alias. `CaptureArtifact.Dropped.noTurn` counts dropped events outside any turn.
- `CaptureArtifact.jsonl()` writes `eventLines` in its header, and `decode(jsonl:)` throws `DecodingError.truncated` for a file
  with a different number of event lines.
- The plain-import consumer package (`Tests/Consumer`) has an XCTest target that runs the documented diagnostics example;
  `.github/ci.sh smoke` runs it. The example asserts the execution count before it reads the second attempt, so a regression
  fails with the expectation instead of crashing.

### Changed

- Defined when development stops. Contributors and coding agents stop changing code once every founding principle
  has supporting evidence, the required checks pass and zero known blockers remain for the documented scope.
- `SimBackend` records its scripted tool call in `RunSpec.capture` like a provider's: started and ended paired by the call's
  id inside the attempt that ran it, with the issuing response unknown (`PROVIDER_LINK_UNKNOWN`). `RunResult.tools` is unchanged.
- `ToolAgent` checks a call's tool and arguments before it records an entry into the tool body. The model-facing texts
  (`FAIL: unknown tool …`, `FAIL: missing argument '…'`, `FAIL: <error>`), the spans and the hook order are unchanged.

## 0.3.2

### Added

- `WebTools.httpFetch(userAgent:)` returns the built-in web downloader (same Accept header and 25-second timeout) sending the
  given `User-Agent`, so a client can choose its own without writing a fetcher. `WebTools.httpFetch` and the `WebTools()` default
  still send `Mozilla/5.0 (Macintosh) GameStudio/1`.
- `MCPLaunch.serverName` names the host's tool server for every CLI backend: Claude Code's `--mcp-config` key and
  `--allowedTools` entry, Codex's `mcp_servers.<name>` keys and Gemini's settings, and so the qualified tool names models see and
  runs record (`mcp__<name>__<tool>`). New overloads `MCPLaunch(command:args:env:serverName:)`,
  `CLIStream.run(…hostServer:…)` and `StreamSummary.line(_:hostServer:)` take the name. The 0.3.1 signatures remain and use
  `MCPLaunch.defaultServerName` (`studio`), so existing hosts, transcripts and activity lines are unchanged. A name other than 1–32 lowercase letters, digits and hyphens fails the run before the CLI starts with
  `invalid MCP server name "<name>": use 1-32 lowercase letters, digits and hyphens`.

### Fixed

- An extra MCP server whose id equals the host's server name is left out. Before, it replaced the host's server for Claude Code
  and Gemini and added a second, conflicting set of `mcp_servers.studio` keys for Codex.
- Activity lines drop the host's `mcp__<name>__` prefix only at the start of a Claude Code tool name, not anywhere in it.

### Changed

- Documentation only: `WebDocumentLoader.init` documents its default `User-Agent` (`swilchain-rag/0.1`, unchanged) and that a
  custom `fetch` does not use it, and `AgentTerm` no longer describes itself as Studio's. The term_* tool descriptions that MCP
  listings advertise are unchanged.

- Documented the release acceptance criteria, the decision to move 0.3.1 into maintenance, and the conditions for reopening work.

## 0.3.1

### Fixed

- `SQLiteRetriever.embedPending(limit:)` embeds the passages it selected with the same model instance that selected them. In
  0.3.0 it asked the embedder provider again before embedding; if that second lookup returned nil, it reported the passages
  as tried without calling any model and stored no vectors.
- README: the install example is now a complete `Package.swift` with `platforms: [.macOS(.v14)]`. Without it, a new package
  defaults to an older macOS and SwiftPM refuses SwilChain's products ("requires minimum platform version 14.0").
- `SwilChainCore` compiles against the macOS 14 SDK. In 0.3.0 it failed in Swift 6 mode because `os.Logger` is not
  `Sendable` in that SDK; `Middleware.swift` now imports `os` with `@preconcurrency`. All 13 targets and the README example
  compile with Swift 6.4.2 and the macOS 14.4 SDK, with warnings as errors. Nothing has yet been built or run on a macOS 14
  host.

## 0.3.0

### Upgrading from 0.2.0

`swift package diagnose-api-breaking-changes 0.2.0` reports no breaking changes detected against 0.2.0, so code that built
against 0.2.0 builds against 0.3.0. (`SwilChainFoundationModels` is new and has no 0.2.0 baseline.) These behavior changes
can still affect callers:

- **Step limit:** a turn that runs out of steps throws `StepLimitExceeded` instead of `SwilError.runtime`, with the same text.
  Code that matched `SwilError.runtime` to detect the limit must catch `StepLimitExceeded`. A cancelled turn throws
  `CancellationError`, even during its last allowed step, and is never retried.
- **Stricter JSON:** `JSON.parse` follows RFC 8259 and refuses `+1`, `01`, `00`, `1.`, `1.e5`, `.5` and `\u` escapes shorter
  than four hex digits. `NaN`, `Infinity` and `-Infinity` still read, and records written by `dump()` read back unchanged. An
  MCP server answers such input with `-32700 parse error`.
- **SQLite text:** a string containing NUL now round-trips through `SQLiteDatabase`. A value 0.2.0 already wrote was cut at
  its first NUL when it was stored, and it stays cut: 0.3.0 reads it as stored and cannot restore the lost bytes.
- **A2A conversations:** a contextId continues a conversation only for the client that started it, and the task store saves
  that client under `client`. A task store written by 0.2.0 has no `client` and continues its contexts as before. An agent
  that keys its own history only by `thread` (the contextId) still shares that history with every client that names the same
  contextId; key it by something the client cannot choose if clients must not see each other's turns.
- **Tracing:** `ToolAgent` also records `agent` and `llm` spans, so code that reads spans by kind should filter on `tool`.
- **Gemini CLI backend:** a transcript without a `result` line now fails the run instead of returning its partial text.
- **State graphs:** a cancelled async `StateGraph.run` or `resume` starts no more steps and throws `CancellationError`.
- **MCP client:** `tools()` and `remoteTools()` follow every `tools/list` page, and malformed listings fail with new error
  texts (listed under the MCP client fix below).

**Tested environments.** The release was built with warnings as errors and its full test suite passed on macOS 27.2 with the
macOS 27.2 SDK. Before a tag is released, CI builds and tests it on macOS 15 and macOS 26 and runs the `FoundationModelsLLM`
tests on macOS 26. The deployment target is macOS 14, but no build has run on macOS 14. The `FoundationModelsLLM` tests
replace the model's availability answer; live inference with Apple's on-device model, including cancellation while it runs,
has not been verified.

### New

- Streaming agent turns: `Agent.stream(_:)` returns `AsyncThrowingStream<AgentEvent, Error>` with `.step`, `.textDelta`,
  `.toolCall`, `.toolResult` and a final `.done(AgentOutput)`. `ToolAgent` streams each model call through `LLM.stream`,
  `RouterAgent` forwards the chosen agent's events, and any other agent gets a default stream with one `.done`. Stopping
  iteration cancels the turn, and `ToolAgent` checks for cancellation before each model call.
- Guardrails: a `Guardrail` checks a turn's input, each tool call before it runs, each tool answer before the model reads it,
  and the output, and allows, rewrites or blocks (`GuardrailCheck`, `GuardrailStage`, `GuardrailVerdict`). A blocked input or
  output throws `GuardrailBlocked` and the turn is not added to the history; a blocked tool call or answer becomes the tool's
  `FAIL` answer. Guardrails run in order and fail closed: one that throws fails the turn. `FunctionGuardrail` wraps a closure
  and `RedactingGuardrail` replaces secrets that `Redactor` recognises. Pass them as `ToolAgent(guardrails:)` or list them in
  an `@AgentBuilder` block (`AgentConfiguration.guardrails`).
- Parallel tool calls: the tool calls of one model reply run at the same time, up to `ToolAgent.Settings.parallelToolCalls`
  (default 4) or `Limits(parallelToolCalls:)`, and their answers reach the model in call order. Synchronous tools still run
  on the agent's queue, which is serial by default, so they keep running one at a time unless the queue is concurrent.
- Declarative agents: list an agent's parts in an `@AgentBuilder` closure, `try await ToolAgent(name:llm:) { … }`. Core adds
  `AgentComponent`, `AgentConfiguration` and the components `Instructions`, `ModelSettings`, `Limits`, `Retrieval`, `Recall`,
  `History` and `Tracing`. Any `Tool`, `[any Tool]` or `ToolRegistry` can be listed directly. `SubAgent` (SwilChainAgents),
  `MCPServer` (SwilChainMCP) and `RemoteAgent` (SwilChainA2A) add other agents, MCP servers and A2A agents. `if`, `for`,
  `switch` and `if #available` work in the block, and custom components compose through `body`. Building fails on a component
  error, duplicate or empty tool names, or a second `Retrieval`, `Recall`, `History` or `Tracing`.
- `AgentTool` offers any `Agent` as a tool. The sub-agent's thread is the caller's thread plus `/<name>`, and calls nested more
  than `maxDepth` (4) agents deep answer `FAIL`. `AgentContext.current` (a task-local that `ToolAgent` sets for each turn) tells
  async tools which agent, thread and depth called them.
- New product `SwilChainFoundationModels`: `FoundationModelsLLM` runs Apple's on-device model (macOS 26 and later) as an `LLM`,
  with tools and structured output. It is weak-linked, and with an SDK that has no FoundationModels the module is empty.
- `MCPClient(_:client:url:headers:)` speaks MCP's Streamable HTTP transport. It accepts JSON and SSE replies, echoes
  `Mcp-Session-Id`, and starts a new session when the server answers 404.
- `ToolAgent.Settings` gains `temperature`.
- Fix: an `A2AServer` listening on port 0 advertised port 0 in its card; the card now names the port it got.
- Middleware: an `AgentMiddleware` runs `beforeLLM`, `afterLLM`, `beforeTool`, `afterTool` and `onError` around each model call
  and tool call of a `ToolAgent`. Middleware runs in the order listed and before the guardrails, so a guardrail still has the
  last word. A hook that throws fails the turn. `Hooks` wraps closures. `RetryPolicy` retries transient model failures
  (dropped connections, broken streams, HTTP 408, 409, 429 and 5xx) with exponential backoff, and `LoggingMiddleware` logs to
  the unified log. List middleware in an `@AgentBuilder` block (`AgentConfiguration.middleware`) or pass
  `ToolAgent(middleware:)`.
- Tracing: `ToolAgent` now also records each turn (an `agent` span) and each model call (an `llm` span, with model, usage and
  cost), and its tool spans nest under their turn. Code that reads spans by kind should filter on `tool`. New in
  SwilChainTrace: `OSLogTracer` writes spans to the unified log and as signpost intervals for Instruments.
  `OpenTelemetryTracer` exports them over OTLP/HTTP (JSON) with the OpenTelemetry GenAI attributes, in batches, with a bounded
  queue (`dropped`, `flush()`). `NoopTracer`'s async spans no longer leave the calling task.
- Typed tools: `TypedTool` decodes its arguments into a `ToolArguments` type and offers the model the schema derived from it.
  `ArgumentInfo` adds descriptions and bounds, and arguments that do not decode are a `FAIL` answer that names the field.
  `JSONSchema(for:)` derives the schema of any `Decodable` type. No macro and no dependency.
- Testing: `MockLLM` replays scripted replies (text, tool calls, failures, closures), records each request and streams text word
  by word.
- Errors and cancellation: a turn that runs out of steps throws `StepLimitExceeded` instead of `SwilError.runtime`, with the
  same text. A cancelled turn throws `CancellationError`, even when its model call then failed, and is never retried.
- Examples and docs: `Examples/Chat.swift` is a streamed chat with history, a typed tool, retries, logging and signposts. New
  DocC articles cover middleware, retries and cancellation, typed tools and testing agents, and SwilChainTrace has a landing
  page.
- CI: a pull request gets a report of public API changes since the latest release, and a plain semver tag whose build passes
  publishes a GitHub release from its section of this changelog.

### Fixes and changes

- Examples use plain imports: the six files in `Examples` import only public products, so each can be copied into a
  consumer package as is. Before, they imported `@_spi(Internal)`, which a consumer does not need for these calls.
- Retrieval vectors follow their passage's text: `SQLiteRetriever` stores an embedding only while its passage still has the
  text that was embedded. Before, a document updated or removed while one of its passages was being embedded (after the index
  commit, before the vector write) could have the old text's vector stored on the new passage, because SQLite gives the new
  passage the deleted one's row id; searches by meaning then matched the old text. `embedPending` documents its count: the
  passages it tried, at most `limit`, including any the model could not embed, which are tried again on every call.
- Memory recall fills `k`: `RetrieverMemory.recall` skips injection suspects and texts it has already listed before counting
  to `k`, so the overfetched candidates take their places. Before, it cut to `k` first, so a suspect or the same lesson in a
  second scope left fewer than `k` items (none for `k` = 1 when the first candidate was a suspect).
- A2A server: a turn continues the agent's conversation only when the same client sends it with the same contextId as the
  previous turn. Before, another client that named the same contextId continued that conversation, and the first client's next
  turn then held the other client's message. The task store keeps the conversation's client under `client` beside `context`;
  a store without it continues its context as before. An agent that keeps a history per `thread` (the contextId) still shares
  it with every client that names the same contextId. The docs now give the task states and transitions, that `maxWaiting`
  counts every client's unfinished tasks and that `recover()` belongs before serving. They also say what `KVTaskStore` does
  when its backing store fails: it acknowledges what it could not save, and a turn whose start or end was not saved stays
  unfinished until `recover()`.
- State graphs: a cancelled async `StateGraph.run` (or `resume`) now starts no more steps. The step in progress runs on;
  if it finishes, its checkpoint is saved and the run throws `CancellationError`. Before, the run went on with the next step,
  so a cycle of synchronous nodes (which run outside the task and cannot see the cancellation) never stopped, and an agent
  node after a cancelled step still started. A node that throws on cancellation is not saved and runs again on resume, as
  before. The synchronous run is unchanged. The docs now say when a step replays and that a node with outside effects
  must make them idempotent. `FairScheduler.tick` documents the jobs left claimed but not started when `starting` throws,
  and `waitAll` documents that it also waits for jobs started while it waits.
- HTTP server accepts the full 1,048,576-byte request body advertised by `HTTPServer.maxBody`. The request line and
  headers retain their own 1 MiB limit.
- MCP client: `tools()` and `remoteTools()` follow `nextCursor` through every page of `tools/list` (they returned only the first
  page) and cache only a complete listing. A cursor the server already sent fails the listing with
  `<label> repeated tools/list cursor <cursor>`, and a page without a `tools` array with
  `<label> answered tools/list without a tools list`. A listing that a new session or server process interrupts starts over
  from the first page in that session, once (it combined pages of both sessions); a cursor is never sent to a session other
  than the one that issued it (an expired session's cursor was sent again to its replacement, and a stdio server that stopped
  between pages could hand its cursor to the server started in its place), and a second interruption fails the listing with
  `<label> started a new session again while listing tools`. `{"tools":[]}` is an empty listing; `{}` is malformed. Writing
  to a stdio server that has exited now fails with EPIPE instead of raising SIGPIPE in the client's process. A new `initialize` no longer sends the
  session id of a handshake that failed, which servers refused. Over Streamable HTTP, a request ends at its reply even if the server keeps the
  SSE stream open (it waited for the stream to close), and its timeout now covers the whole exchange, so progress events no
  longer extend it; it fails with `<label> did not answer <method> within <n>s`, as over stdio. A message with the request's
  id that has a `method` is the server's own request, not the reply. A server that answers `initialize` with an error fails
  the request with that error (it was ignored); a stdio server that fails to initialize is stopped, and the next request
  starts a new one.
- Cancellation: a cancelled `ToolAgent` turn whose model answers anyway (its response had already arrived) now throws
  `CancellationError` instead of returning that answer and adding it to the history, and a cancelled turn starts no further
  tool calls, including the remaining calls of the current reply and a call whose `beforeTool` middleware, tool-call guardrail
  or tool span (on an async or a synchronous tracer) was being opened when the turn was cancelled; that span is closed as
  failed with `CancellationError()`. A turn cancelled while its last allowed step's tools run throws `CancellationError`,
  not `StepLimitExceeded`. A synchronous tool that has started still runs to the end.
  The cancellation tests no longer assume the model has started when `.step` arrives; they cover cancellation before the model
  is called, during the call, during a retry wait and after a stream is dropped.
- Streamed answers: a `ToolAgent` model call that is retried reports its `.step(n)` again before the next attempt, so a display
  can drop the text deltas the failed attempt sent. The chat example now prints each answer once, from `.done`, so it shows the
  answer of a model that only implements `complete` (it printed a blank line), the rewritten answer of an output guardrail, and
  neither text sent before a tool call nor text from a failed attempt. Its `show(_:write:progress:)` passes the provisional
  text of the model call in progress to a display that can replace it. The streaming guide shows the same pattern.
- Telemetry flush: `OpenTelemetryTracer.flush()` now returns only after every span that ended before the call has been
  exported or dropped, including a batch that was already being exported (it could return while that export was still
  running). It throws the first export error among those batches after sending the rest. Batches are exported one at a time,
  in the order their spans ended, so a slow collector no longer gets one concurrent export per full batch: at most `maxQueue`
  spans wait and at most `batchSize` are being exported, and `dropped` counts the rest. A cancelled `flush` stops waiting and
  throws `CancellationError`. The spans are still sent, and an export that has started is not cancelled. The interval timer
  that a `flush` cancels no longer fires afterwards, which sent a span ended after the flush before its own interval.
- SQLite text keeps every byte: `SQLiteDatabase` binds text parameters with their UTF-8 length and reads text columns by their
  byte count, so a string containing NUL (`"a\u{0}b"`, `char(97,0,98)`) is no longer cut at the first NUL when written,
  queried or read. Empty strings, SQL NULL and multibyte text are unchanged. `blobScan` now throws when a step fails instead
  of ending the scan early as if it had finished.
- Source compatibility with 0.2.0: `ToolAgent.init(name:llm:tools:settings:memory:retriever:conversation:tracer:queue:)` and
  `ToolAgent.Settings.init(system:model:effort:maxTokens:maxSteps:memoryScope:recallK:recallChars:scopes:retrieveK:passageChars:toolResultChars:)`
  are back as forwarding initializers, so code that stores them as functions compiles again. A call that either initializer
  accepts still picks the current one. `swift package diagnose-api-breaking-changes 0.2.0` now reports no breaking changes.
- JSON numbers follow RFC 8259: `JSON.parse` now refuses `+1`, `01`, `00`, `1.`, `1.e5` and `.5` (it read them as numbers), so
  an MCP server answers them with its usual `-32700 parse error`. A `\u` escape must have four hex digits (`\u-000` read as NUL).
  `NaN`, `Infinity` and `-Infinity` still read everywhere, and stored records written by `dump()` or the earlier Python
  engine read back and rewrite to the same text. A `TypedTool` integer argument given `2.5` or `1e20` now answers
  `FAIL: count: expected an integer`, naming the field, instead of `FAIL: arguments: The given data was not valid JSON.`.
  Only a value that no integer type can hold is named, so a valid `Int64` such as `9e18` is not blamed for another field.
  The docs now say that `argumentInfo` is keyed by coding key and that a nested type's entries give descriptions only.
- Gemini CLI backend: a transcript with no `result` line now fails the run, as it does for Claude Code and Codex. Such a
  transcript comes from a CLI that stopped early, and the adapter used to return its partial text as a success. With exit
  code 0 its error is `exit 0`. A `result` whose `status` is `error` also fails the run, with the result's `error.message`
  as the error text. It is classified like any other error, so a quota message marks the run as throttled. A `tool_result`
  whose `status` is `error` now records that error on its entry in `RunResult.tools`. `StreamSummary` shows such a result as
  `❌ <message>` instead of `✅ finished`. A successful Gemini turn is unchanged.
  The Claude Code, Codex and Gemini parsers, `CLIStream` and `RetryingBackend` now have their own synthetic-transcript tests
  that need no CLI login. Some of them run a stand-in process.
- README: the install snippet asks for 0.3.0 and runs a tool agent with an offline fixture model, and the declarative sample
  names the products it needs, including SwilChainMCP.
- Agent terminal: a command never runs outside its folder. `AgentTerm.run` answers `FAIL: could not start a terminal`
  when the root folder does not exist, and `Pty` returns nil for a missing `cwd`. Before, the child's failed `chdir` went
  unnoticed and the command ran in the host's own working folder, unsandboxed when the sandbox was off.
- Agent terminal: `term_read`, `term_write` and `term_run` keep showing new output once a session has filled its 20,000-line
  scrollback. Before, every line dropped from the top of the scrollback shifted the rows under the read position, so later
  output was skipped. `TermScreen.dropped` counts the dropped rows.
- Agent terminal: `lines` below 10 now keeps the end of the output. `lines: 5` showed the first 5 lines and then
  `… n lines omitted …`, with none of the last lines. At 10 and above, the reply still starts with the first 5 lines.
- Agent terminal: an `AgentTerm.run` whose task is already cancelled answers `FAIL: cancelled; the command was not started`
  and starts no command or session. Cancelled while a command runs, `run` stops waiting at once and the command stays a
  session to read or stop, as before. When two reads wait on a session that exits, the host's log gets one exit line
  (it got one per read).
- Process helpers: `Sh.run` with a cancellation token that is already cancelled no longer starts the command, and still
  returns -9. Before, the command ran until the first 50 ms check killed it. `Sh.stream` and `LineProc` close their pipes when
  a launch fails and when the process has finished. Before, they leaked 2 and 6 descriptors per failed launch, and 1 and 2 per
  finished run. A CLI backend call through `CLIStream` leaked 2.
- On-device model: when a turn makes the same tool call more than once, `FoundationModelsLLM` now replays each call with its
  own result, and a further identical call goes back to the agent. Before, every repeat got the last result, so the model
  read two dice rolls of 4 and 2 as 2 and 2 and never asked for a third roll. A completion whose task is already cancelled
  now throws `CancellationError` before it opens a session. Before, it ran the model, or on a Mac without the model it threw
  the unavailable error after the availability check, which took about 5 seconds here. A completion cancelled during that
  check also throws `CancellationError` and opens no session. Before, it went on to the model, or threw the unavailable
  error. These are the only two checks: how a cancellation ends a model that is already running is up to FoundationModels
  and is not verified. The docs now say that `toolChoice` cannot force a call and that `stream` delivers only the final event.
- CI: the macOS 15 job also builds the tests with warnings as errors (two tests awaited the synchronous
  `HTTPServer.listen(answer:)`), builds and runs `Tests/Consumer`, a client that uses plain imports only, and names each
  failed test with its first assertion, or the test that was running when the process stopped. A macOS 26 job records the
  OS, Xcode, Swift and SDK versions, runs the FoundationModels tests, fails when the replay or cancellation regression is
  missing, skipped or failing, and checks that DocC documents `FoundationModelsLLM`. Another macOS 26 job reruns the
  cancellation tests up to 25 times. Releases wait for both. The public API job reports unchanged, changed (a warning, as
  before) or not compared. A missing baseline or a failed comparison now fails the job; before, it gave the warning for
  changed API. The job runs on macOS 26, so `SwilChainFoundationModels` is compared once a release contains it. After each
  push to `main` and weekly, extended checks report line coverage per product, run Thread Sanitizer on the concurrency
  tests and benchmark retrieval and trace draining against the previous revision. Thread Sanitizer reads its suppressions
  from `.github/tsan-suppressions.txt`. Its one entry covers `FairScheduler`, whose accesses run one at a time on the actor's
  `DispatchSerialQueue` executor but which TSan reported as races. `.github/ci.sh` runs each check locally.

## 0.2.0

- First public release, from a fresh source snapshot of `0.1.1`. The API and behaviour are unchanged.
- The repository is `github.com/0123azhar/swilchain-public`, so the SwiftPM package identity is now `swilchain-public`. Depend on
  `.package(url: "https://github.com/0123azhar/swilchain-public.git", .upToNextMinor(from: "0.2.0"))` and name products with `package: "swilchain-public"`.
- Adds the MIT `LICENSE`, `CONTRIBUTING.md` and `SECURITY.md`. Earlier private history and tags are not published.

## 0.1.1

- `Sh.run` waits for a termination signal instead of `Process.waitUntilExit()`, which polled the run loop and added about 60 ms to every short command (25 short runs: 1.74 s → 0.03 s).
- `JSON.parse` refuses anything after the value: `{"a":1}}` and `[1] x` parsed as `null` because the `nil` in a ternary became `JSON.null`. It also refuses nesting deeper than `JSON.maxDepth` (256) instead of overflowing the stack on hostile input such as 1 MB of `[`.
- `HTTPServer.query` drops an empty name (`=x`) instead of reading it as the name `x`.
- Tests are grouped by module under `Tests/SwilChainTests/<Module>/`, one file per unit, with new process, JSON, query and retry-matrix tests.

## 0.1.0

Initial SwiftPM release for macOS 14 and later, as the standalone package `SwilChain` (identity `swilchain`).

- Compose agents from model completions, tools, conversation memory and scoped retrieval. Route between agents or checkpoint a state graph in memory or SQLite.
- Stream Anthropic Messages and OpenAI-compatible Chat Completions over HTTP, or host a Claude Code, Codex, Gemini or simulated CLI backend.
- Index documents with SQLite FTS5 and optionally fuse keyword results with Core ML embeddings. Record agent and tool spans with SQLite tracing.
- Publish and consume MCP tools over the supported transports. Serve A2A agents over HTTP and use remote agents as local agents or tools.
- Each of the twelve framework modules has its own library product. The package includes a DocC guide and four tested examples.
- Internals shared with first-party clients are SPI (`@_spi(Internal)`), outside the public API and documentation.
