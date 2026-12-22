# SwilChain + azarga Studio — C4 model

## 1 · System context · azarga Studio

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; indirect neighbours are related through another neighbour; relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Context
title 1 · System context · azarga Studio
System(studio, "azarga Studio", "Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
System_Ext(swilchain, "SwilChain", "Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies#59; Studio is its first client.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets#59; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server#59; provides github_* tools (issues, PRs, actions, releases).")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected#59; Release.execute uses a service simulator for soak.")
System_Ext(x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
System_Ext(x_a2a, "Remote A2A client", "[ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call#59; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
System_Ext(x_devices, "Test devices", "Real devices used by DeviceRun for acceptance proof (no agent involved).")
System_Ext(x_github, "GitHub", "Hosts both repos#59; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
Rel(owner, studio, "Queues work, approves releases, inspects runs", "SwiftUI app / studio CLI / owner MCP")
Rel(studio, owner, "Sends approval requests and failure notices", "Notify (macOS notification [ASSUMPTION]) (async)")
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(studio, swilchain, "Built on 12 of 13 products, pinned exact 0.4.0", "SwiftPM")
Rel(studio, x_claude, "Spawns agent turns", "child process, stream-json stdout (async)")
Rel(studio, x_codex, "Spawns agent turns#59; installs skills", "child process (exec / app-server) (async)")
Rel(studio, x_gemini, "Spawns agent turns", "child process (async)")
Rel(x_claude, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_codex, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_gemini, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_claude, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_codex, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_gemini, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(studio, x_xcode, "Builds, tests, installs#59; proxies xcode_* tools", "xcodebuild/simctl/devicectl#59; MCP stdio")
Rel(x_xcode, x_devices, "Installs and launches builds", "devicectl / USB or network")
Rel(studio, x_vscode, "Proxies vscode_* tools", "MCP [ASSUMPTION: stdio]")
Rel(studio, x_ghmcp, "Proxies github_* tools", "MCP JSON-RPC stdio")
Rel(x_ghmcp, x_github, "Calls GitHub API", "HTTPS REST/GraphQL")
Rel(studio, x_asc, "Uploads approved releases (live upload not yet selected)", "ASC API [ASSUMPTION] (async)")
Rel(studio, x_steam, "Uploads approved releases", "Steamworks [ASSUMPTION] (async)")
Rel(x_a2a, studio, "Submits tasks that become work rows", "A2A JSON-RPC over HTTP (async)")
Rel(x_github, swilchain, "Runs CI and publishes tagged releases", "GitHub Actions, macOS runners (async)")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 2 · Containers · azarga Studio

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; `Db` = data store; `System_Boundary` = the view's own elements; relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Container
title 2 · Containers · azarga Studio
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_a2a, "Remote A2A client", "[ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn.")
Container_Ext(sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore#59; providers and integrations are separate products.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets#59; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server#59; provides github_* tools (issues, PRs, actions, releases).")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected#59; Release.execute uses a service simulator for soak.")
System_Ext(x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
System_Boundary(boundary, "azarga Studio") {
  Container(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
  Container(st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve #lt;code#gt;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
  Container(st_rolemcp, "Role MCP server", "studio mcp --role #lt;role#gt; --project --work#59; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
  Container(st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  ContainerDb(st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
  ContainerDb(st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
  ContainerDb(st_home, "Studio home", "Directory ~/.game-studio (GAME_STUDIO_HOME)", "Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it.")
  ContainerDb(st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
  Container(st_plugin, "game-studio plugin", "Claude Code plugin format (plugins/game-studio)", "14 skills, 7 gs-* agents, hooks, templates (apple, swift, godot, project) loaded by Claude Code#59; mirrored to Codex.")
  Container(st_gs, "gs scripts", "python3 / bash", "Plugin helpers: gstate.py state, build, notarize, uploads.")
  ContainerDb(st_gsstate, "Plugin state", "JSON file .game/state.json", "Plugin-side project state, separate from studio.db (loose end 9).")
  Container(st_instcodex, "Codex sync", "install_codex.py + studio aimem", "Keeps Claude Code and Codex in sync: installs the plugin's skills/agents and shared memory into Codex.")
}
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(owner, st_app, "Queues work, approves, reads diagnostics", "SwiftUI")
Rel(owner, st_cli, "Runs run --drain, approve #lt;code#gt;, diag", "Terminal")
Rel(x_claude, st_cli, "Calls owner tools (game-studio MCP) [ASSUMPTION: served by studio CLI]", "MCP JSON-RPC stdio")
Rel(x_a2a, st_cli, "Submits A2A tasks [ASSUMPTION: studio serve hosts Remote]", "A2A JSON-RPC over HTTP (async)")
Rel(st_app, st_core, "Calls in-process", "Swift")
Rel(st_cli, st_core, "Calls in-process", "Swift")
Rel(st_rolemcp, st_core, "Hosts role MCPServer from", "Swift")
Rel(st_core, sc_lib, "Imports 12 products (@_exported, @_spi(Internal)), exact 0.4.0", "SwiftPM")
Rel(st_core, st_db, "Reads/writes work, wf, steps, spans, audit, evidence, approvals, leases", "SQLite WAL")
Rel(st_core, st_caps, "Writes and reads capture artifacts", "JSON files")
Rel(st_core, st_home, "Reads config and locates state", "filesystem, GAME_STUDIO_HOME")
Rel(st_core, st_repo, "Creates work branches, commits with trailers", "git")
Rel(st_core, x_claude, "Spawns agent turn", "child process, stream-json (async)")
Rel(st_core, x_codex, "Spawns agent turn", "child process (async)")
Rel(st_core, x_gemini, "Spawns agent turn", "child process (async)")
Rel(x_claude, st_rolemcp, "Launches (Providers.mcpCommand) and calls role tools", "MCP JSON-RPC stdio")
Rel(x_codex, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(x_gemini, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(st_rolemcp, st_repo, "Writes files, runs commands and builds in write scope", "filesystem, pty")
Rel(st_rolemcp, st_db, "Audits tool calls#59; rag_search#59; records", "SQLite WAL")
Rel(st_rolemcp, x_xcode, "apple_build/test/install_launch#59; xcode_* via mcpbridge", "xcodebuild/simctl/devicectl#59; MCP stdio")
Rel(st_rolemcp, x_vscode, "vscode_* tools", "MCP")
Rel(st_rolemcp, x_ghmcp, "github_* tools", "MCP stdio")
Rel(st_core, x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(st_core, x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION] (async)")
Rel(st_core, x_steam, "Release.execute", "Steamworks [ASSUMPTION] (async)")
Rel(st_core, owner, "Approval request + Notify", "Notify (async)")
Rel(x_claude, st_plugin, "Loads skills, agents, hooks", "Claude Code plugin")
Rel(st_plugin, st_gs, "Runs helper scripts", "python3 / bash")
Rel(st_gs, st_gsstate, "Reads/writes plugin state", "JSON file")
Rel(st_gs, x_xcode, "Builds and notarizes", "xcodebuild/notarytool [ASSUMPTION]")
Rel(st_instcodex, x_codex, "Installs plugin skills/agents and shared memory", "python3, file copy")
Rel(sc_lib, x_claude, "Spawns CLI and parses stream (backends)", "Process + CLIStream (async)")
Rel(sc_lib, x_codex, "Spawns CLI (backends)", "Process + CLIStream (async)")
Rel(sc_lib, x_gemini, "Spawns CLI (backends)", "Process + CLIStream (async)")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 3 · Components · StudioCore

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; `Db` = data store; `Container_Boundary` = the view's own elements; relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Component
title 3 · Components · StudioCore
Container_Ext(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
Container_Ext(st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve #lt;code#gt;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
Container_Ext(st_rolemcp, "Role MCP server", "studio mcp --role #lt;role#gt; --project --work#59; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
ContainerDb_Ext(st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
ContainerDb_Ext(st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
ContainerDb_Ext(st_home, "Studio home", "Directory ~/.game-studio (GAME_STUDIO_HOME)", "Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets#59; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server#59; provides github_* tools (issues, PRs, actions, releases).")
ContainerDb_Ext(st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected#59; Release.execute uses a service simulator for soak.")
System_Ext(x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
Component_Ext(sc_a2a, "SwilChainA2A", "Swift (792 loc)", "A2AServer, A2AClient, RemoteAgent, KVTaskStore (bounded retention).")
Component_Ext(sc_embed, "SwilChainEmbed", "Swift (142 loc), CoreML", "CoreMLEmbedder, EmbedderLoader.")
Component_Ext(sc_backends, "SwilChainBackends", "Swift (1028 loc)", "ClaudeCode / Codex / Gemini / Sim backends, RetryingBackend, BackendHost, CLIStream (child-process stream parsing).")
Component_Ext(sc_tools, "SwilChainTools", "Swift (1211 loc)", "ToolRegistry, Sandbox (macOS sandbox), AgentFiles, AgentTerm (pty), WebTools.")
Component_Ext(sc_rag, "SwilChainRAG", "Swift (628 loc), SQLite FTS5", "SQLiteRetriever (FTS5 + vector fusion), filters, chunkers, WebDocumentLoader.")
Component_Ext(sc_memory, "SwilChainMemory", "Swift (439 loc)", "Blackboard, KVConversationMemory, RetrieverMemory.")
Component_Ext(sc_trace, "SwilChainTrace", "Swift (397 loc)", "SQLiteTracer, OSLogTracer, OpenTelemetryTracer.")
Component_Ext(sc_store, "SwilChainStore", "Swift (271 loc), system sqlite3", "SQLiteDatabase and SQLiteCheckpointer.")
Component_Ext(sc_agents, "SwilChainAgents", "Swift (1451 loc)", "ToolAgent, BackendAgent, StateGraph, Router, SubAgent, FairScheduler, TurnCapture.")
Component_Ext(sc_mcp, "SwilChainMCP", "Swift (605 loc), JSON-RPC over stdio/HTTP", "MCPServer, MCPClient, MCPToolServer.")
Component_Ext(sc_http, "SwilChainHTTP", "Swift (545 loc)", "HTTPServer, HTTPLLM, CompletionFrames.")
Component_Ext(sc_core, "SwilChainCore", "Swift (4818 loc, 20 files)", "Protocols and value types, zero dependencies: LLM, Tool, Retriever, Memory, KeyValueStore, Tracer, Checkpointer, middleware, guardrails, AgentBuilder DSL, Capture.")
Container_Boundary(boundary, "StudioCore") {
  Component(wiring, "Wiring", "Wiring.swift", "Composition root: the only place framework objects meet Config and DB. Builds A2AServer, KVTaskStore, EmbedderLoader, StudioBackendHost, Sandbox, WebTools, SQLiteRetriever, FilterChain, WebDocumentLoader, Blackboard, KVConversationMemory, RetrieverMemory, SQLiteTracer.")
  Component(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:#lt;project#gt; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
  Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph#59; resumes at the saved next step#59; does every check, commit, record and release call around agents.")
  Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier#59; builds the prompt#59; records steps#59; validates typed output against a strict schema#59; fails over or tiers up#59; Experts.control handles owner pause/cancel.")
  Component(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends#59; Providers.get(p).run(RunSpec)#59; Providers.mcpCommand launches the role MCP server.")
  Component(mcpserver, "MCPServer", "MCPServer.swift on SwilChain MCPToolServer", "One role server per run (research / planning / engineer / qa / release)#59; role allow-lists, write-scope checks, audited tool calls.")
  Component(agenttools, "AgentTools", "AgentTools.swift on SwilChainTools", "file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools)#59; rag_search, repo_*, record tools#59; apple_* and ui_* produce evidence.")
  Component(bridges, "MCP bridges", "XcodeMCP, VSCodeMCP, GitHubMCP (StdioMCP client)", "Proxy xcode_*, vscode_*, github_* tools from external MCP servers into the role server.")
  Component(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server#59; inserts work rows.")
  Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
  Component(approvals, "Approvals & Release", "Approvals, Release, Notify, AppStoreConnect", "Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications.")
  Component(proof, "Proof & verification", "Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification", "Proof ledger per acceptance criterion vs candidate sha#59; runChecks (Apple.build/test or owner Checks.run) -#gt; evidence rows#59; DeviceRun on real devices#59; Learn classifier + routing labels#59; QA findings.")
  Component(board, "Board & knowledge", "Board, Rag, Lessons, Embed", "Git-blob-bound notes (Blackboard), RAG index, Lessons (RetrieverMemory over RAG), embeddings.")
  Component(captures, "Captures", "Captures, CaptureFixture, CaptureLive", "Opt-in CaptureSession per step (begin/finish -#gt; CaptureArtifact)#59; CaptureLive serves captures on 127.0.0.1 with a bearer token.")
  Component(diag, "Diagnostics", "Diag (948 loc), Diagnose, RunDump, Replay, Soak", "Reads the same records (studio.db, captures) to explain runs: studio diag, diagnose_work, run dumps, replay, soak tests.")
  Component(misc, "Project ops", "Projects, Git, Apple, Simulator, Sync, AIMem, Setup, Restore", "Project registry, Git.commit with Studio-Work/Studio-Node trailers (revert partial edits on blocked fix), Apple build/test, simulator control, sync, shared memory, setup, restore points.")
}
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(owner, st_app, "Queues work, approves, reads diagnostics", "SwiftUI")
Rel(owner, st_cli, "Runs run --drain, approve #lt;code#gt;, diag", "Terminal")
Rel(x_claude, st_cli, "Calls owner tools (game-studio MCP) [ASSUMPTION: served by studio CLI]", "MCP JSON-RPC stdio")
Rel(x_claude, st_rolemcp, "Launches (Providers.mcpCommand) and calls role tools", "MCP JSON-RPC stdio")
Rel(x_codex, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(x_gemini, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(st_rolemcp, st_repo, "Writes files, runs commands and builds in write scope", "filesystem, pty")
Rel(st_rolemcp, st_db, "Audits tool calls#59; rag_search#59; records", "SQLite WAL")
Rel(st_rolemcp, x_xcode, "apple_build/test/install_launch#59; xcode_* via mcpbridge", "xcodebuild/simctl/devicectl#59; MCP stdio")
Rel(st_rolemcp, x_vscode, "vscode_* tools", "MCP")
Rel(st_rolemcp, x_ghmcp, "github_* tools", "MCP stdio")
Rel(sc_a2a, sc_http, "Serves A2A over", "Swift import")
Rel(sc_a2a, sc_agents, "Wraps agents as remote tasks", "Swift import")
Rel(sc_a2a, sc_core, "Depends on", "Swift import")
Rel(sc_mcp, sc_tools, "Exposes ToolRegistry tools", "Swift import")
Rel(sc_mcp, sc_http, "HTTP transport", "Swift import")
Rel(sc_mcp, sc_core, "Depends on", "Swift import")
Rel(sc_agents, sc_backends, "BackendAgent runs backends", "Swift import")
Rel(sc_agents, sc_core, "Depends on", "Swift import")
Rel(sc_embed, sc_core, "Implements Embedder", "Swift import")
Rel(sc_backends, sc_core, "Depends on", "Swift import")
Rel(sc_tools, sc_core, "Implements Tool", "Swift import")
Rel(sc_http, sc_core, "Implements LLM (HTTPLLM)", "Swift import")
Rel(sc_memory, sc_core, "Implements Memory", "Swift import")
Rel(sc_rag, sc_store, "Stores index in SQLite", "Swift import")
Rel(sc_rag, sc_core, "Implements Retriever", "Swift import")
Rel(sc_trace, sc_store, "Writes spans to SQLite", "Swift import")
Rel(sc_trace, sc_core, "Implements Tracer", "Swift import")
Rel(sc_store, sc_core, "Implements Checkpointer, KeyValueStore", "Swift import")
Rel(sc_backends, x_claude, "Spawns claude -p stream-json", "Process + CLIStream (async)")
Rel(sc_backends, x_codex, "Spawns codex exec", "Process + CLIStream (async)")
Rel(sc_backends, x_gemini, "Spawns gemini", "Process + CLIStream (async)")
Rel(st_app, wiring, "Builds framework objects via", "Swift call")
Rel(st_cli, wiring, "Builds framework objects via", "Swift call")
Rel(st_cli, sched, "run --drain ticks", "Swift call")
Rel(st_app, diag, "Diagnostics screen reads", "Swift call")
Rel(st_rolemcp, mcpserver, "Starts role server", "Swift call")
Rel(sched, workflow, "Starts Workflow.run(workId) on a FairScheduler thread", "Swift call (async)")
Rel(sched, dbmod, "Expires/claims leases, reads work rows", "Swift call")
Rel(workflow, experts, "Runs agent steps via Experts.dispatch", "Swift call")
Rel(workflow, dbmod, "Checkpoints wf, writes steps and spans", "Swift call")
Rel(workflow, approvals, "Requests approval, builds manifest, executes release", "Swift call")
Rel(workflow, proof, "runChecks, Proof.ledger, DeviceRun, Learn", "Swift call")
Rel(workflow, board, "Records notes and lessons", "Swift call")
Rel(workflow, misc, "Git.commit after build/debug/quick_fix", "Swift call")
Rel(experts, providers, "Providers.get(p).run(RunSpec)", "Swift call")
Rel(experts, mcpserver, "Selects one role server per run", "MCPLaunch config")
Rel(experts, captures, "Captures.begin / finish", "Swift call")
Rel(experts, dbmod, "steps, audit, routes, board", "Swift call")
Rel(experts, board, "Reads Lessons and Board notes for the prompt", "Swift call")
Rel(mcpserver, agenttools, "Registers role tools", "Swift call")
Rel(mcpserver, bridges, "Proxies external MCP tools", "Swift call")
Rel(mcpserver, dbmod, "Audits each call (hash chain, redacted args)", "Swift call")
Rel(ownerside, mcpserver, "Serves owner tools through", "Swift call")
Rel(ownerside, dbmod, "Inserts work rows (queue_work, A2A task)", "Swift call")
Rel(diag, dbmod, "Reads the same records", "Swift call")
Rel(diag, st_caps, "Reads capture artifacts", "JSON files")
Rel(dbmod, st_db, "Reads/writes", "SQLite WAL")
Rel(dbmod, st_home, "Locates studio.db under GAME_STUDIO_HOME", "filesystem")
Rel(captures, st_caps, "Writes step-M.json, keeps newest 20", "JSON files")
Rel(providers, x_claude, "Spawns agent CLI child process", "Process, stream-json (async)")
Rel(providers, x_codex, "Spawns agent CLI child process", "Process (async)")
Rel(providers, x_gemini, "Spawns agent CLI child process", "Process (async)")
Rel(bridges, x_xcode, "xcode_* tools via mcpbridge", "MCP stdio")
Rel(bridges, x_vscode, "vscode_* tools", "MCP")
Rel(bridges, x_ghmcp, "github_* tools", "MCP stdio")
Rel(agenttools, st_repo, "Files, commands and builds in the workdir", "filesystem, pty in Sandbox")
Rel(misc, st_repo, "Commits with Studio-Work trailers#59; reverts partial edits", "git")
Rel(misc, x_xcode, "Apple.build / test, simulator", "xcodebuild, simctl")
Rel(proof, x_xcode, "DeviceRun installs and launches", "devicectl")
Rel(proof, dbmod, "Writes evidence rows", "Swift call")
Rel(approvals, owner, "Approval request + Notify", "Notify (async)")
Rel(approvals, x_asc, "Uploads release (not yet live)", "ASC API [ASSUMPTION] (async)")
Rel(approvals, x_steam, "Uploads release", "Steamworks [ASSUMPTION] (async)")
Rel(approvals, dbmod, "approvals, decisions, audit", "Swift call")
Rel(board, dbmod, "board, kv, rag index", "Swift call")
Rel(wiring, sc_a2a, "A2AServer, KVTaskStore", "Swift import")
Rel(wiring, sc_embed, "EmbedderLoader", "Swift import")
Rel(wiring, sc_backends, "StudioBackendHost", "Swift import")
Rel(wiring, sc_tools, "Sandbox, WebTools", "Swift import")
Rel(wiring, sc_rag, "SQLiteRetriever, FilterChain, WebDocumentLoader", "Swift import")
Rel(wiring, sc_memory, "Blackboard, KVConversationMemory, RetrieverMemory", "Swift import")
Rel(wiring, sc_trace, "SQLiteTracer", "Swift import")
Rel(wiring, sc_store, "SQLiteDatabase, SQLiteCheckpointer", "Swift import")
Rel(workflow, sc_agents, "ProductPipeline -#gt; StateGraph", "Swift import")
Rel(experts, sc_agents, "Router.best / route", "Swift import")
Rel(sched, sc_agents, "FairScheduler", "Swift import")
Rel(providers, sc_backends, "Backend typealiases, RetryingBackend", "Swift import")
Rel(mcpserver, sc_mcp, "MCPToolServer", "Swift import")
Rel(ownerside, sc_mcp, "OwnerMCP -#gt; MCPToolServer", "Swift import")
Rel(ownerside, sc_http, "Remote -#gt; HTTPServer", "Swift import")
Rel(bridges, sc_mcp, "MCPClient", "Swift import")
Rel(agenttools, sc_tools, "AgentFiles, AgentTerm (imports SwilChainAgents unused)", "Swift import")
Rel(dbmod, sc_store, "SQLiteDatabase", "Swift import")
Rel(captures, sc_core, "CaptureSession (0.4.0)", "Swift import")
Rel(st_app, ownerside, "Queues work, records approvals", "Swift call")
Rel(st_cli, ownerside, "approve #lt;code#gt;#59; serves owner MCP and Remote", "Swift call")
Rel(st_cli, diag, "studio diag", "Swift call")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 4 · Code · Workflow / ProductPipeline

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cx_pipeline["ProductPipeline"] {
  <<Swift enum/struct>>
  +routes: [String: Set#lt;String#gt;]  // 16 nodes
  +entry(kind) -#gt; node
  +run(workId)  // Workflow.run
}
class cd_graph["StateGraph"] {
  <<Swift final class>>
  +init(nodes, asyncNodes, routes)
  +start(thread, initial) -#gt; Checkpoint
  +run(thread, from, attrs) -#gt; JSON
  +resume(thread, initial, attrs) -#gt; JSON
}
cx_pipeline --> cd_graph : runs on
```

## 4 · Code · Experts / Models / Adaptive

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cx_dispatch["Experts"] {
  <<Swift>>
  +static dispatch(workId, node, kind, title, instructions, model, ...) -#gt; typed JSON
  -route() // Models.choice, Quota, Router.best/route
  -checkBudget()
  +control(workId)  // pause/cancel
}
class cd_router["Router"] {
  <<Swift enum + RouterAgent actor>>
  +best(...) / route(...)
  RouteVerdict
  RouterAgent(name, agents, judge)
}
class cd_retry["RetryingBackend"] {
  <<Swift struct>>
  +init(inner: SyncAgentBackend, host: BackendHost)
  +run(RunSpec, onSession) async throws -#gt; RunResult
}
class cx_captures["Captures"] {
  <<Swift>>
  +begin(step) -#gt; CaptureSession?
  +finish(session) -#gt; CaptureArtifact
  newest 20 per work item
}
cx_dispatch --> cd_router : Router.best/route
cx_dispatch --> cd_retry : runs RunSpec
cx_dispatch --> cx_captures : begin/finish
```

## 4 · Code · Providers

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cx_host["StudioBackendHost"] {
  <<Swift>>
  +binary(backend) -#gt; String
  +mcpCommand(role, project, run, actor) -#gt; MCPLaunch
  +isCancelled(run) throws -#gt; Bool
}
class cd_host["BackendHost"] {
  <<Swift protocol>>
  +binary(backend) -#gt; String
  +settings(backend) -#gt; BackendSettings
  +nativeTools(RunSpec) -#gt; Set#lt;String#gt;
  +mcpCommand(role, project, run, actor) -#gt; MCPLaunch
  +extraMCPServers() -#gt; [JSON]
  +isCancelled(run) throws -#gt; Bool
}
cx_host ..|> cd_host : implements
```

## 4 · Code · Captures

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cx_captures["Captures"] {
  <<Swift>>
  +begin(step) -#gt; CaptureSession?
  +finish(session) -#gt; CaptureArtifact
  newest 20 per work item
}
class cx_dispatch["Experts"] {
  <<Swift>>
  +static dispatch(workId, node, kind, title, instructions, model, ...) -#gt; typed JSON
  -route() // Models.choice, Quota, Router.best/route
  -checkBudget()
  +control(workId)  // pause/cancel
}
class cd_cap["CaptureSession"] {
  <<Swift final class (0.4.0)>>
  CaptureLimits / CapturePrivacy
  CaptureEvent(id), CaptureLink, CaptureWhy
  -#gt; CaptureArtifact (Codable)
  CaptureExpectations
}
cx_dispatch --> cx_captures : begin/finish
cx_captures *-- cd_cap : wraps
```

## 1 · System context · SwilChain

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; indirect neighbours are related through another neighbour; relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Context
title 1 · System context · SwilChain
System(swilchain, "SwilChain", "Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies#59; Studio is its first client.")
Person(extdev, "Framework consumer", "[ASSUMPTION] Any Swift developer who imports the public SwilChain package into their own macOS app. Not drawn in the source diagram#59; implied by the public repo and the plain-import consumer check.")
System_Ext(studio, "azarga Studio", "Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server.")
System_Ext(x_github, "GitHub", "Hosts both repos#59; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server#59; provides github_* tools (issues, PRs, actions, releases).")
Rel(extdev, swilchain, "Imports library products", "SwiftPM")
Rel(studio, swilchain, "Built on 12 of 13 products, pinned exact 0.4.0", "SwiftPM")
Rel(studio, x_ghmcp, "Proxies github_* tools", "MCP JSON-RPC stdio")
Rel(x_ghmcp, x_github, "Calls GitHub API", "HTTPS REST/GraphQL")
Rel(x_github, swilchain, "Runs CI and publishes tagged releases", "GitHub Actions, macOS runners (async)")
Rel(swilchain, x_fm, "Generates on-device completions", "FoundationModels (macOS 26)")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 2 · Containers · SwilChain

Key: plain macro = in scope; `_Ext` = outside this view's scope or external; `System_Boundary` = the view's own elements; relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Container
title 2 · Containers · SwilChain
Container_Ext(st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call#59; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
System_Ext(x_github, "GitHub", "Hosts both repos#59; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
System_Boundary(boundary, "SwilChain") {
  Container(sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore#59; providers and integrations are separate products.")
  Container(sc_examples, "Examples", "SwiftPM executable target", "7 runnable examples: Chat, Declarative, RAG, MCP, A2A, ToolAgent, BuildLogDiagnostics.")
  Container(sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
  Container(sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products#59; proves the public API works without @testable or SPI.")
  Container(sc_ci, "ci.sh", "bash (.github/ci.sh)", "build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26.")
  Container(sc_docc, "DocC archives", "DocC", "[ASSUMPTION] 13 documentation archives, one per product, built by CI#59; publication target not drawn.")
}
Rel(x_claude, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_codex, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_gemini, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(st_core, sc_lib, "Imports 12 products (@_exported, @_spi(Internal)), exact 0.4.0", "SwiftPM")
Rel(st_core, x_claude, "Spawns agent turn", "child process, stream-json (async)")
Rel(st_core, x_codex, "Spawns agent turn", "child process (async)")
Rel(st_core, x_gemini, "Spawns agent turn", "child process (async)")
Rel(sc_lib, x_claude, "Spawns CLI and parses stream (backends)", "Process + CLIStream (async)")
Rel(sc_lib, x_codex, "Spawns CLI (backends)", "Process + CLIStream (async)")
Rel(sc_lib, x_gemini, "Spawns CLI (backends)", "Process + CLIStream (async)")
Rel(sc_lib, x_fm, "On-device completions (FoundationModelsLLM)", "FoundationModels")
Rel(sc_lib, x_llmapi, "HTTPLLM completions [ASSUMPTION]", "HTTPS")
Rel(sc_examples, sc_lib, "Imports products", "Swift import")
Rel(sc_tests, sc_lib, "Tests every target#59; FrameworkRulesTests", "swift test")
Rel(sc_tests, sc_examples, "Runs examples as tests", "SwiftPM dependency")
Rel(sc_consumer, sc_lib, "Plain import (all 13)", "SwiftPM path dependency")
Rel(sc_ci, sc_tests, "build -warnings-as-errors, swift test", "bash, swift")
Rel(sc_ci, sc_consumer, "Builds plain-import client", "swift build")
Rel(sc_ci, sc_docc, "Builds 13 DocC archives", "swift package / docc")
Rel(x_github, sc_ci, "Runs on push, PR and tag (macOS 14 + 26)", "GitHub Actions (async)")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 3 · Components · SwilChain libraries

Key: plain macro = in scope; `_Ext` = outside this view's scope or external; `Container_Boundary` = the view's own elements; relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Component
title 3 · Components · SwilChain libraries
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call#59; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
Container_Ext(sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products#59; proves the public API works without @testable or SPI.")
Component_Ext(wiring, "Wiring", "Wiring.swift", "Composition root: the only place framework objects meet Config and DB. Builds A2AServer, KVTaskStore, EmbedderLoader, StudioBackendHost, Sandbox, WebTools, SQLiteRetriever, FilterChain, WebDocumentLoader, Blackboard, KVConversationMemory, RetrieverMemory, SQLiteTracer.")
Component_Ext(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph#59; resumes at the saved next step#59; does every check, commit, record and release call around agents.")
Component_Ext(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier#59; builds the prompt#59; records steps#59; validates typed output against a strict schema#59; fails over or tiers up#59; Experts.control handles owner pause/cancel.")
Component_Ext(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:#lt;project#gt; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
Component_Ext(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends#59; Providers.get(p).run(RunSpec)#59; Providers.mcpCommand launches the role MCP server.")
Component_Ext(mcpserver, "MCPServer", "MCPServer.swift on SwilChain MCPToolServer", "One role server per run (research / planning / engineer / qa / release)#59; role allow-lists, write-scope checks, audited tool calls.")
Component_Ext(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server#59; inserts work rows.")
Component_Ext(bridges, "MCP bridges", "XcodeMCP, VSCodeMCP, GitHubMCP (StdioMCP client)", "Proxy xcode_*, vscode_*, github_* tools from external MCP servers into the role server.")
Component_Ext(agenttools, "AgentTools", "AgentTools.swift on SwilChainTools", "file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools)#59; rag_search, repo_*, record tools#59; apple_* and ui_* produce evidence.")
Component_Ext(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component_Ext(captures, "Captures", "Captures, CaptureFixture, CaptureLive", "Opt-in CaptureSession per step (begin/finish -#gt; CaptureArtifact)#59; CaptureLive serves captures on 127.0.0.1 with a bearer token.")
Container_Boundary(boundary, "SwilChain libraries") {
  Component(sc_core, "SwilChainCore", "Swift (4818 loc, 20 files)", "Protocols and value types, zero dependencies: LLM, Tool, Retriever, Memory, KeyValueStore, Tracer, Checkpointer, middleware, guardrails, AgentBuilder DSL, Capture.")
  Component(sc_store, "SwilChainStore", "Swift (271 loc), system sqlite3", "SQLiteDatabase and SQLiteCheckpointer.")
  Component(sc_trace, "SwilChainTrace", "Swift (397 loc)", "SQLiteTracer, OSLogTracer, OpenTelemetryTracer.")
  Component(sc_backends, "SwilChainBackends", "Swift (1028 loc)", "ClaudeCode / Codex / Gemini / Sim backends, RetryingBackend, BackendHost, CLIStream (child-process stream parsing).")
  Component(sc_tools, "SwilChainTools", "Swift (1211 loc)", "ToolRegistry, Sandbox (macOS sandbox), AgentFiles, AgentTerm (pty), WebTools.")
  Component(sc_http, "SwilChainHTTP", "Swift (545 loc)", "HTTPServer, HTTPLLM, CompletionFrames.")
  Component(sc_mcp, "SwilChainMCP", "Swift (605 loc), JSON-RPC over stdio/HTTP", "MCPServer, MCPClient, MCPToolServer.")
  Component(sc_a2a, "SwilChainA2A", "Swift (792 loc)", "A2AServer, A2AClient, RemoteAgent, KVTaskStore (bounded retention).")
  Component(sc_agents, "SwilChainAgents", "Swift (1451 loc)", "ToolAgent, BackendAgent, StateGraph, Router, SubAgent, FairScheduler, TurnCapture.")
  Component(sc_rag, "SwilChainRAG", "Swift (628 loc), SQLite FTS5", "SQLiteRetriever (FTS5 + vector fusion), filters, chunkers, WebDocumentLoader.")
  Component(sc_memory, "SwilChainMemory", "Swift (439 loc)", "Blackboard, KVConversationMemory, RetrieverMemory.")
  Component(sc_embed, "SwilChainEmbed", "Swift (142 loc), CoreML", "CoreMLEmbedder, EmbedderLoader.")
  Component(sc_fm, "SwilChainFoundationModels", "Swift (228 loc), macOS 26 only", "FoundationModelsLLM. Not used by Studio.")
}
Rel(x_claude, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_codex, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_gemini, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(sc_a2a, sc_http, "Serves A2A over", "Swift import")
Rel(sc_a2a, sc_agents, "Wraps agents as remote tasks", "Swift import")
Rel(sc_a2a, sc_core, "Depends on", "Swift import")
Rel(sc_mcp, sc_tools, "Exposes ToolRegistry tools", "Swift import")
Rel(sc_mcp, sc_http, "HTTP transport", "Swift import")
Rel(sc_mcp, sc_core, "Depends on", "Swift import")
Rel(sc_agents, sc_backends, "BackendAgent runs backends", "Swift import")
Rel(sc_agents, sc_core, "Depends on", "Swift import")
Rel(sc_fm, sc_core, "Implements LLM", "Swift import")
Rel(sc_embed, sc_core, "Implements Embedder", "Swift import")
Rel(sc_backends, sc_core, "Depends on", "Swift import")
Rel(sc_tools, sc_core, "Implements Tool", "Swift import")
Rel(sc_http, sc_core, "Implements LLM (HTTPLLM)", "Swift import")
Rel(sc_memory, sc_core, "Implements Memory", "Swift import")
Rel(sc_rag, sc_store, "Stores index in SQLite", "Swift import")
Rel(sc_rag, sc_core, "Implements Retriever", "Swift import")
Rel(sc_trace, sc_store, "Writes spans to SQLite", "Swift import")
Rel(sc_trace, sc_core, "Implements Tracer", "Swift import")
Rel(sc_store, sc_core, "Implements Checkpointer, KeyValueStore", "Swift import")
Rel(sc_backends, x_claude, "Spawns claude -p stream-json", "Process + CLIStream (async)")
Rel(sc_backends, x_codex, "Spawns codex exec", "Process + CLIStream (async)")
Rel(sc_backends, x_gemini, "Spawns gemini", "Process + CLIStream (async)")
Rel(sc_fm, x_fm, "Generates on-device", "FoundationModels")
Rel(sc_http, x_llmapi, "HTTPLLM completions [ASSUMPTION]", "HTTPS")
Rel(sc_consumer, sc_core, "Plain import (all 13 products)", "Swift import")
Rel(sched, workflow, "Starts Workflow.run(workId) on a FairScheduler thread", "Swift call (async)")
Rel(sched, dbmod, "Expires/claims leases, reads work rows", "Swift call")
Rel(workflow, experts, "Runs agent steps via Experts.dispatch", "Swift call")
Rel(workflow, dbmod, "Checkpoints wf, writes steps and spans", "Swift call")
Rel(experts, providers, "Providers.get(p).run(RunSpec)", "Swift call")
Rel(experts, mcpserver, "Selects one role server per run", "MCPLaunch config")
Rel(experts, captures, "Captures.begin / finish", "Swift call")
Rel(experts, dbmod, "steps, audit, routes, board", "Swift call")
Rel(mcpserver, agenttools, "Registers role tools", "Swift call")
Rel(mcpserver, bridges, "Proxies external MCP tools", "Swift call")
Rel(mcpserver, dbmod, "Audits each call (hash chain, redacted args)", "Swift call")
Rel(ownerside, mcpserver, "Serves owner tools through", "Swift call")
Rel(ownerside, dbmod, "Inserts work rows (queue_work, A2A task)", "Swift call")
Rel(providers, x_claude, "Spawns agent CLI child process", "Process, stream-json (async)")
Rel(providers, x_codex, "Spawns agent CLI child process", "Process (async)")
Rel(providers, x_gemini, "Spawns agent CLI child process", "Process (async)")
Rel(wiring, sc_a2a, "A2AServer, KVTaskStore", "Swift import")
Rel(wiring, sc_embed, "EmbedderLoader", "Swift import")
Rel(wiring, sc_backends, "StudioBackendHost", "Swift import")
Rel(wiring, sc_tools, "Sandbox, WebTools", "Swift import")
Rel(wiring, sc_rag, "SQLiteRetriever, FilterChain, WebDocumentLoader", "Swift import")
Rel(wiring, sc_memory, "Blackboard, KVConversationMemory, RetrieverMemory", "Swift import")
Rel(wiring, sc_trace, "SQLiteTracer", "Swift import")
Rel(wiring, sc_store, "SQLiteDatabase, SQLiteCheckpointer", "Swift import")
Rel(workflow, sc_agents, "ProductPipeline -#gt; StateGraph", "Swift import")
Rel(experts, sc_agents, "Router.best / route", "Swift import")
Rel(sched, sc_agents, "FairScheduler", "Swift import")
Rel(providers, sc_backends, "Backend typealiases, RetryingBackend", "Swift import")
Rel(mcpserver, sc_mcp, "MCPToolServer", "Swift import")
Rel(ownerside, sc_mcp, "OwnerMCP -#gt; MCPToolServer", "Swift import")
Rel(ownerside, sc_http, "Remote -#gt; HTTPServer", "Swift import")
Rel(bridges, sc_mcp, "MCPClient", "Swift import")
Rel(agenttools, sc_tools, "AgentFiles, AgentTerm (imports SwilChainAgents unused)", "Swift import")
Rel(dbmod, sc_store, "SQLiteDatabase", "Swift import")
Rel(captures, sc_core, "CaptureSession (0.4.0)", "Swift import")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 4 · Code · SwilChainCore

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cd_llm["LLM"] {
  <<Swift protocol>>
  +id: String
  +complete(CompletionRequest) async throws -#gt; Completion
  +stream(CompletionRequest) -#gt; AsyncThrowingStream#lt;CompletionEvent, Error#gt;
}
class cd_tool["Tool"] {
  <<Swift protocol>>
  +name: String
  +inputSchema: JSONSchema
  +hints: ToolHints
  +call(JSON) async throws -#gt; String
}
class cd_ret["Retriever / Memory"] {
  <<Swift protocols>>
  +search(RetrievalQuery) async throws -#gt; [Document]
  +embed(text, query) async -#gt; [Float]?
  +remember(MemoryItem) async throws -#gt; String
  +recall(query, scope, k, maxChars) async throws -#gt; [MemoryItem]
}
class cd_ckpt["Checkpointer"] {
  <<Swift protocol>>
  +load(thread) async throws -#gt; Checkpoint?
  +save(thread, Checkpoint) async throws
}
class cd_tracer["Tracer"] {
  <<Swift protocol>>
  +openSpan(kind, name, attrs, parent, started) async -#gt; Int
  +closeSpan(id, SpanEnd) async
  Auditor.record(event, actor, scope, run, ref, data)
  KeyValueStore.get/set(key)
}
class cd_mw["AgentMiddleware"] {
  <<Swift protocol>>
  +beforeLLM / afterLLM
  +beforeTool / afterTool
  +onError(error, attempt, ctx) -#gt; ErrorRecovery
  +onToolFailure(failure, ctx) -#gt; ToolRetryDecision
  Guardrail.check(check, ctx) -#gt; GuardrailVerdict
}
class cd_build["AgentBuilder DSL"] {
  <<Swift result builder>>
  @resultBuilder AgentBuilder
  MockLLM (scripted model)
  Redactor
  OutputModel (typed output)
}
class cd_cap["CaptureSession"] {
  <<Swift final class (0.4.0)>>
  CaptureLimits / CapturePrivacy
  CaptureEvent(id), CaptureLink, CaptureWhy
  -#gt; CaptureArtifact (Codable)
  CaptureExpectations
}
class cd_toolagent["ToolAgent"] {
  <<Swift actor>>
  +respond(AgentInput)
  +stream(AgentInput)
}
class cd_graph["StateGraph"] {
  <<Swift final class>>
  +init(nodes, asyncNodes, routes)
  +start(thread, initial) -#gt; Checkpoint
  +run(thread, from, attrs) -#gt; JSON
  +resume(thread, initial, attrs) -#gt; JSON
}
class cd_sqlckpt["SQLiteCheckpointer"] {
  <<Swift>>
  +load(thread)
  +save(thread, checkpoint)
}
class cd_sqltracer["SQLiteTracer"] {
  <<Swift>>
  +openSpan(...)
  +closeSpan(...)
}
class cx_captures["Captures"] {
  <<Swift>>
  +begin(step) -#gt; CaptureSession?
  +finish(session) -#gt; CaptureArtifact
  newest 20 per work item
}
cd_toolagent --> cd_llm : calls model
cd_toolagent --> cd_tool : dispatches tools
cd_toolagent --> cd_mw : runs hooks
cd_graph --> cd_ckpt : checkpoints after every step
cd_graph --> cd_tracer : opens spans
cd_sqlckpt ..|> cd_ckpt : implements
cd_sqltracer ..|> cd_tracer : implements
cx_captures *-- cd_cap : wraps
```

## 4 · Code · SwilChainStore

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cd_sqlite["SQLiteDatabase"] {
  <<Swift class over sqlite3>>
  +exec / query(sql, params)
}
class cd_sqlckpt["SQLiteCheckpointer"] {
  <<Swift>>
  +load(thread)
  +save(thread, checkpoint)
}
class cd_ckpt["Checkpointer"] {
  <<Swift protocol>>
  +load(thread) async throws -#gt; Checkpoint?
  +save(thread, Checkpoint) async throws
}
class cd_sqltracer["SQLiteTracer"] {
  <<Swift>>
  +openSpan(...)
  +closeSpan(...)
}
cd_sqlckpt ..|> cd_ckpt : implements
cd_sqlckpt --> cd_sqlite : stores in
cd_sqltracer --> cd_sqlite : stores in
```

## 4 · Code · SwilChainTrace

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cd_sqltracer["SQLiteTracer"] {
  <<Swift>>
  +openSpan(...)
  +closeSpan(...)
}
class cd_tracer["Tracer"] {
  <<Swift protocol>>
  +openSpan(kind, name, attrs, parent, started) async -#gt; Int
  +closeSpan(id, SpanEnd) async
  Auditor.record(event, actor, scope, run, ref, data)
  KeyValueStore.get/set(key)
}
class cd_sqlite["SQLiteDatabase"] {
  <<Swift class over sqlite3>>
  +exec / query(sql, params)
}
cd_sqltracer ..|> cd_tracer : implements
cd_sqltracer --> cd_sqlite : stores in
```

## 4 · Code · SwilChainBackends

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cd_backend["AgentBackend"] {
  <<Swift protocol>>
  +name: String
  +run(RunSpec, onSession) async throws -#gt; RunResult
}
class cd_host["BackendHost"] {
  <<Swift protocol>>
  +binary(backend) -#gt; String
  +settings(backend) -#gt; BackendSettings
  +nativeTools(RunSpec) -#gt; Set#lt;String#gt;
  +mcpCommand(role, project, run, actor) -#gt; MCPLaunch
  +extraMCPServers() -#gt; [JSON]
  +isCancelled(run) throws -#gt; Bool
}
class cd_retry["RetryingBackend"] {
  <<Swift struct>>
  +init(inner: SyncAgentBackend, host: BackendHost)
  +run(RunSpec, onSession) async throws -#gt; RunResult
}
class cd_clib["CLI backends"] {
  <<ClaudeCodeBackend, CodexBackend, GeminiBackend>>
  +run(RunSpec, onSession) -#gt; RunResult
}
class cx_dispatch["Experts"] {
  <<Swift>>
  +static dispatch(workId, node, kind, title, instructions, model, ...) -#gt; typed JSON
  -route() // Models.choice, Quota, Router.best/route
  -checkBudget()
  +control(workId)  // pause/cancel
}
class cx_host["StudioBackendHost"] {
  <<Swift>>
  +binary(backend) -#gt; String
  +mcpCommand(role, project, run, actor) -#gt; MCPLaunch
  +isCancelled(run) throws -#gt; Bool
}
cd_retry ..|> cd_backend : implements and wraps inner
cd_retry --> cd_host : reads settings
cd_clib ..|> cd_backend : implements
cd_clib --> cd_host : binary, mcpCommand
cx_dispatch --> cd_retry : runs RunSpec
cx_host ..|> cd_host : implements
```

## 4 · Code · SwilChainAgents

Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal.

```mermaid
classDiagram
class cd_agent["Agent"] {
  <<Swift protocol>>
  +name: String
  +respond(AgentInput) async throws -#gt; AgentOutput
  +stream(AgentInput) -#gt; AsyncThrowingStream#lt;AgentEvent, Error#gt;
}
class cd_toolagent["ToolAgent"] {
  <<Swift actor>>
  +respond(AgentInput)
  +stream(AgentInput)
}
class cd_graph["StateGraph"] {
  <<Swift final class>>
  +init(nodes, asyncNodes, routes)
  +start(thread, initial) -#gt; Checkpoint
  +run(thread, from, attrs) -#gt; JSON
  +resume(thread, initial, attrs) -#gt; JSON
}
class cd_router["Router"] {
  <<Swift enum + RouterAgent actor>>
  +best(...) / route(...)
  RouteVerdict
  RouterAgent(name, agents, judge)
}
class cd_fair["FairScheduler"] {
  <<Swift actor>>
  +init(maxParallel, threadPrefix, stackSize)
  +pick(n, from: [Job], claim) -#gt; [Job]
  +start(Job, body)
  +reap() -#gt; Int
}
class cd_llm["LLM"] {
  <<Swift protocol>>
  +id: String
  +complete(CompletionRequest) async throws -#gt; Completion
  +stream(CompletionRequest) -#gt; AsyncThrowingStream#lt;CompletionEvent, Error#gt;
}
class cd_tool["Tool"] {
  <<Swift protocol>>
  +name: String
  +inputSchema: JSONSchema
  +hints: ToolHints
  +call(JSON) async throws -#gt; String
}
class cd_mw["AgentMiddleware"] {
  <<Swift protocol>>
  +beforeLLM / afterLLM
  +beforeTool / afterTool
  +onError(error, attempt, ctx) -#gt; ErrorRecovery
  +onToolFailure(failure, ctx) -#gt; ToolRetryDecision
  Guardrail.check(check, ctx) -#gt; GuardrailVerdict
}
class cd_ckpt["Checkpointer"] {
  <<Swift protocol>>
  +load(thread) async throws -#gt; Checkpoint?
  +save(thread, Checkpoint) async throws
}
class cd_tracer["Tracer"] {
  <<Swift protocol>>
  +openSpan(kind, name, attrs, parent, started) async -#gt; Int
  +closeSpan(id, SpanEnd) async
  Auditor.record(event, actor, scope, run, ref, data)
  KeyValueStore.get/set(key)
}
class cx_pipeline["ProductPipeline"] {
  <<Swift enum/struct>>
  +routes: [String: Set#lt;String#gt;]  // 16 nodes
  +entry(kind) -#gt; node
  +run(workId)  // Workflow.run
}
class cx_dispatch["Experts"] {
  <<Swift>>
  +static dispatch(workId, node, kind, title, instructions, model, ...) -#gt; typed JSON
  -route() // Models.choice, Quota, Router.best/route
  -checkBudget()
  +control(workId)  // pause/cancel
}
cd_toolagent ..|> cd_agent : implements
cd_toolagent --> cd_llm : calls model
cd_toolagent --> cd_tool : dispatches tools
cd_toolagent --> cd_mw : runs hooks
cd_router ..> cd_agent : routes between
cd_graph --> cd_ckpt : checkpoints after every step
cd_graph --> cd_tracer : opens spans
cx_pipeline --> cd_graph : runs on
cx_dispatch --> cd_router : Router.best/route
```

## 0 · System landscape

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Context
title 0 · System landscape
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Person(extdev, "Framework consumer", "[ASSUMPTION] Any Swift developer who imports the public SwilChain package into their own macOS app. Not drawn in the source diagram#59; implied by the public repo and the plain-import consumer check.")
System(studio, "azarga Studio", "Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server.")
System(swilchain, "SwilChain", "Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies#59; Studio is its first client.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call#59; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets#59; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_devices, "Test devices", "Real devices used by DeviceRun for acceptance proof (no agent involved).")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server#59; provides github_* tools (issues, PRs, actions, releases).")
System_Ext(x_github, "GitHub", "Hosts both repos#59; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected#59; Release.execute uses a service simulator for soak.")
System_Ext(x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
System_Ext(x_a2a, "Remote A2A client", "[ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn.")
Rel(owner, studio, "Queues work, approves releases, inspects runs", "SwiftUI app / studio CLI / owner MCP")
Rel(studio, owner, "Sends approval requests and failure notices", "Notify (macOS notification [ASSUMPTION]) (async)")
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(extdev, swilchain, "Imports library products", "SwiftPM")
Rel(studio, swilchain, "Built on 12 of 13 products, pinned exact 0.4.0", "SwiftPM")
Rel(studio, x_claude, "Spawns agent turns", "child process, stream-json stdout (async)")
Rel(studio, x_codex, "Spawns agent turns#59; installs skills", "child process (exec / app-server) (async)")
Rel(studio, x_gemini, "Spawns agent turns", "child process (async)")
Rel(x_claude, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_codex, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_gemini, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_claude, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_codex, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_gemini, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(studio, x_xcode, "Builds, tests, installs#59; proxies xcode_* tools", "xcodebuild/simctl/devicectl#59; MCP stdio")
Rel(x_xcode, x_devices, "Installs and launches builds", "devicectl / USB or network")
Rel(studio, x_vscode, "Proxies vscode_* tools", "MCP [ASSUMPTION: stdio]")
Rel(studio, x_ghmcp, "Proxies github_* tools", "MCP JSON-RPC stdio")
Rel(x_ghmcp, x_github, "Calls GitHub API", "HTTPS REST/GraphQL")
Rel(studio, x_asc, "Uploads approved releases (live upload not yet selected)", "ASC API [ASSUMPTION] (async)")
Rel(studio, x_steam, "Uploads approved releases", "Steamworks [ASSUMPTION] (async)")
Rel(x_a2a, studio, "Submits tasks that become work rows", "A2A JSON-RPC over HTTP (async)")
Rel(x_github, swilchain, "Runs CI and publishes tagged releases", "GitHub Actions, macOS runners (async)")
Rel(swilchain, x_fm, "Generates on-device completions", "FoundationModels (macOS 26)")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 5 · Dynamic · D1 · Queue and schedule a work item

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; `Db` = data store; relationships are numbered steps `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Dynamic
title 5 · Dynamic · D1 · Queue and schedule a work item
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Container_Ext(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
Component(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server#59; inserts work rows.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
ContainerDb_Ext(st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
Container_Ext(st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve #lt;code#gt;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
Component(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:#lt;project#gt; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph#59; resumes at the saved next step#59; does every check, commit, record and release call around agents.")
Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier#59; builds the prompt#59; records steps#59; validates typed output against a strict schema#59; fails over or tiers up#59; Experts.control handles owner pause/cancel.")
Rel(owner, st_app, "1. Queue work (kind, payload: start / plan / capture)", "SwiftUI")
Rel(st_app, ownerside, "2. Submit work item (same path as OwnerMCP queue_work / A2A task)", "Swift call")
Rel(ownerside, dbmod, "3. INSERT work row", "Swift call")
Rel(dbmod, st_db, "4. Persist work row", "SQLite WAL")
Rel(owner, st_cli, "5. studio run --drain [--wait-quota]", "Terminal")
Rel(st_cli, sched, "6. Scheduler.tick: expire leases (audit lease.expired), Quota.autoRefresh, pick candidates", "Swift call")
Rel(sched, dbmod, "7. Claim repo lease repo:#lt;project#gt;#59; renew every lease_ttl_s / 3", "Swift call")
Rel(sched, workflow, "8. FairScheduler thread studio-work-* runs Workflow.run(workId)", "Swift call (async)")
Rel(workflow, dbmod, "9. checkpointer.load(wf): resume at saved step, else entry(kind)#59; open root span", "Swift call")
Rel(workflow, experts, "10. StateGraph.run(thread: workId) dispatches agent nodes", "Swift call")
Rel(workflow, dbmod, "11. Checkpoint after every step#59; on end finished / blocked / waitForQuota, release lease", "Swift call")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 5 · Dynamic · D2 · Anatomy of one agent step

Key: plain macro = in scope; `_Ext` = outside this view's scope or external; `Db` = data store; relationships are numbered steps `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Dynamic
title 5 · Dynamic · D2 · Anatomy of one agent step
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph#59; resumes at the saved next step#59; does every check, commit, record and release call around agents.")
Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier#59; builds the prompt#59; records steps#59; validates typed output against a strict schema#59; fails over or tiers up#59; Experts.control handles owner pause/cancel.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component(board, "Board & knowledge", "Board, Rag, Lessons, Embed", "Git-blob-bound notes (Blackboard), RAG index, Lessons (RetrieverMemory over RAG), embeddings.")
Component(captures, "Captures", "Captures, CaptureFixture, CaptureLive", "Opt-in CaptureSession per step (begin/finish -#gt; CaptureArtifact)#59; CaptureLive serves captures on 127.0.0.1 with a bearer token.")
Component(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends#59; Providers.get(p).run(RunSpec)#59; Providers.mcpCommand launches the role MCP server.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
Container_Ext(st_rolemcp, "Role MCP server", "studio mcp --role #lt;role#gt; --project --work#59; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
Component(mcpserver, "MCPServer", "MCPServer.swift on SwilChain MCPToolServer", "One role server per run (research / planning / engineer / qa / release)#59; role allow-lists, write-scope checks, audited tool calls.")
Component(agenttools, "AgentTools", "AgentTools.swift on SwilChainTools", "file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools)#59; rag_search, repo_*, record tools#59; apple_* and ui_* produce evidence.")
ContainerDb_Ext(st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
ContainerDb_Ext(st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
Rel(workflow, experts, "1. Experts.dispatch(workId, node, kind, title, instructions, schema)", "Swift call")
Rel(experts, dbmod, "2. Reuse steps row node:attempt if done#59; checkBudget#59; route() via Models.choice, Quota, Router (QA avoids builder's provider)", "Swift call")
Rel(experts, board, "3. Prompt context: Lessons (RetrieverMemory over RAG), Board notes, criteria ids, write scope", "Swift call")
Rel(experts, dbmod, "4. INSERT steps(running), audit agent.start, Spans.open", "Swift call")
Rel(experts, captures, "5. Captures.begin (opt-in CaptureSession)", "Swift call")
Rel(experts, providers, "6. Providers.get(p).run(RunSpec) through RetryingBackend", "Swift call")
Rel(providers, x_claude, "7. Spawn claude -p stream-json#59; save session_id live for resume", "child process (async)")
Rel(x_claude, st_rolemcp, "8. Launch studio mcp --role #lt;role#gt; --project --work#59; call tools", "MCP JSON-RPC stdio")
Rel(st_rolemcp, mcpserver, "9. Start role server#59; enforce allow-list", "Swift call")
Rel(mcpserver, agenttools, "10. file_* / term_* / rag_search / apple_* with write-scope check", "Swift call")
Rel(agenttools, st_repo, "11. Files, commands, builds in workdir", "filesystem, pty")
Rel(mcpserver, dbmod, "12. Audit each call with redacted args (hash chain)", "Swift call")
Rel(experts, captures, "13. Captures.finish -#gt; CaptureArtifact#59; Spans.tools / retries / close (usage, cost, model)", "Swift call")
Rel(captures, st_caps, "14. Write step-M.json + .meta.json (newest 20)", "JSON files")
Rel(experts, dbmod, "15. model.validate (strict schema) ok: steps done, Board.record, Adaptive outcome#59; typed JSON returned to node", "Swift call")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 5 · Dynamic · D3 · Failure and retry paths

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; relationships are numbered steps `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Dynamic
title 5 · Dynamic · D3 · Failure and retry paths
Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier#59; builds the prompt#59; records steps#59; validates typed output against a strict schema#59; fails over or tiers up#59; Experts.control handles owner pause/cancel.")
Component(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends#59; Providers.get(p).run(RunSpec)#59; Providers.mcpCommand launches the role MCP server.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph#59; resumes at the saved next step#59; does every check, commit, record and release call around agents.")
Component(proof, "Proof & verification", "Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification", "Proof ledger per acceptance criterion vs candidate sha#59; runChecks (Apple.build/test or owner Checks.run) -#gt; evidence rows#59; DeviceRun on real devices#59; Learn classifier + routing labels#59; QA findings.")
Component(misc, "Project ops", "Projects, Git, Apple, Simulator, Sync, AIMem, Setup, Restore", "Project registry, Git.commit with Studio-Work/Studio-Node trailers (revert partial edits on blocked fix), Apple build/test, simulator control, sync, shared memory, setup, restore points.")
Component(approvals, "Approvals & Release", "Approvals, Release, Notify, AppStoreConnect", "Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Component(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:#lt;project#gt; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
Rel(experts, providers, "1. run(RunSpec) returns throttled or needs sign-in", "Swift call")
Rel(experts, dbmod, "2. steps throttled#59; audit provider.switched", "Swift call")
Rel(experts, providers, "3. Retry on next provider, or tier up after a failed strict-schema validation", "Swift call")
Rel(workflow, dbmod, "4. No provider left: waitForQuota(until) sets not_before#59; lease released", "Swift call")
Rel(workflow, proof, "5. verify: runChecks fails -#gt; route to debug (bounded by debug_rounds)", "Swift call")
Rel(workflow, experts, "6. debug step (root cause first), then re-verify", "Swift call")
Rel(workflow, misc, "7. Blocked fix: revert partial edits", "Swift call")
Rel(workflow, approvals, "8. give_up / qa_unresolved: Notify.send", "Swift call")
Rel(approvals, owner, "9. Failure notice", "Notify (async)")
Rel(sched, dbmod, "10. Scheduler.recordFailure#59; a restart resumes from checkpoint and reused steps spend nothing", "Swift call")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 5 · Dynamic · D4 · Acceptance, owner gate and release

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; relationships are numbered steps `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Dynamic
title 5 · Dynamic · D4 · Acceptance, owner gate and release
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph#59; resumes at the saved next step#59; does every check, commit, record and release call around agents.")
Component(proof, "Proof & verification", "Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification", "Proof ledger per acceptance criterion vs candidate sha#59; runChecks (Apple.build/test or owner Checks.run) -#gt; evidence rows#59; DeviceRun on real devices#59; Learn classifier + routing labels#59; QA findings.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets#59; Xcode's MCP bridge exposes xcode_* tools.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component(approvals, "Approvals & Release", "Approvals, Release, Notify, AppStoreConnect", "Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Container_Ext(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
Component(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server#59; inserts work rows.")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected#59; Release.execute uses a service simulator for soak.")
Rel(workflow, proof, "1. acceptance_gate: Proof.ledger per criterion vs candidate sha", "Swift call")
Rel(proof, x_xcode, "2. DeviceRun on ready iPhone / iPad / this Mac (no agent)", "devicectl")
Rel(proof, dbmod, "3. evidence (device)#59; failed proof routes to debug", "Swift call")
Rel(workflow, approvals, "4. package: Release.manifest#59; gate: Approvals.request bound to build + metadata digest", "Swift call")
Rel(approvals, owner, "5. Approval request + Notify", "Notify (async)")
Rel(owner, st_app, "6. Approve in app (or studio approve #lt;code#gt;)", "SwiftUI")
Rel(st_app, ownerside, "7. Record approval", "Swift call")
Rel(ownerside, dbmod, "8. approvals row (digest-checked)", "Swift call")
Rel(workflow, approvals, "9. release: Release.execute (idempotent#59; dry-run unless approved)", "Swift call")
Rel(approvals, x_asc, "10. Upload (service simulator for soak#59; live ASC not yet selected)", "ASC API [ASSUMPTION] (async)")
Rel(approvals, dbmod, "11. evidence, decisions, approvals, audit", "Swift call")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 5 · Dynamic · D5 · Explain a run from recorded evidence

Key: plain macro = in scope; `Person` = person; `_Ext` = outside this view's scope or external; `Db` = data store; relationships are numbered steps `label` [technology].

```mermaid
C4Dynamic
title 5 · Dynamic · D5 · Explain a run from recorded evidence
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Container_Ext(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
Component(diag, "Diagnostics", "Diag (948 loc), Diagnose, RunDump, Replay, Soak", "Reads the same records (studio.db, captures) to explain runs: studio diag, diagnose_work, run dumps, replay, soak tests.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
ContainerDb_Ext(st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
ContainerDb_Ext(st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
Rel(owner, st_app, "1. Open Diagnostics for work N", "SwiftUI")
Rel(st_app, diag, "2. Load run", "Swift call")
Rel(diag, dbmod, "3. Read steps, spans, audit, routes, evidence", "Swift call")
Rel(dbmod, st_db, "4. SELECT", "SQLite WAL")
Rel(diag, st_caps, "5. Read CaptureArtifact: events, causal links, retries, cost", "JSON files")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 5 · Dynamic · D6 · SwilChain CI verification

Key: plain macro = in scope; `_Ext` = outside this view's scope or external; relationships are numbered steps `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Dynamic
title 5 · Dynamic · D6 · SwilChain CI verification
System_Ext(x_github, "GitHub", "Hosts both repos#59; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
Container(sc_ci, "ci.sh", "bash (.github/ci.sh)", "build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26.")
Container(sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
Container(sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore#59; providers and integrations are separate products.")
Container(sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products#59; proves the public API works without @testable or SPI.")
Container(sc_docc, "DocC archives", "DocC", "[ASSUMPTION] 13 documentation archives, one per product, built by CI#59; publication target not drawn.")
Rel(x_github, sc_ci, "1. Run on push / PR / tag", "GitHub Actions (async)")
Rel(sc_ci, sc_tests, "2. swift build --build-tests -warnings-as-errors#59; swift test", "bash, swift")
Rel(sc_tests, sc_lib, "3. Per-module tests + FrameworkRulesTests", "swift test")
Rel(sc_ci, sc_consumer, "4. Build plain-import client", "swift build")
Rel(sc_consumer, sc_lib, "5. Import all 13 products", "SwiftPM")
Rel(sc_ci, sc_docc, "6. Build 13 DocC archives", "docc")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 6 · Deployment · Production · Owner's Mac (local only)

Key: plain macro = in scope; `_Ext` = outside this view's scope or external; `Db` = data store; `Deployment_Node` = deployment node (×N = identical nodes); relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Deployment
title 6 · Deployment · Production · Owner's Mac (local only)
Deployment_Node(b_mac, "Owner's Mac", "macOS 14+ (Apple silicon [ASSUMPTION])") {
  Deployment_Node(n_n_kc, "CLI credential stores", "Keychain / CLI config [ASSUMPTION]")
  Deployment_Node(b_n_app, "Studio.app process", "SwiftUI app") {
    Container(i_n_app_st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
    Container(i_n_app_st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  }
  Deployment_Node(b_n_cli, "studio CLI processes", "run --drain, serve, owner MCP") {
    Container(i_n_cli_st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve #lt;code#gt;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
    Container(i_n_cli_st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  }
  Deployment_Node(b_n_agent, "Agent CLI child processes", "one per agent step, up to maxParallel") {
    System_Ext(i_n_agent_x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step#59; streams events, usage and session id#59; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
    System_Ext(i_n_agent_x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
    System_Ext(i_n_agent_x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
  }
  Deployment_Node(b_n_role, "Role MCP server processes", "one per agent step") {
    Container(i_n_role_st_rolemcp, "Role MCP server", "studio mcp --role #lt;role#gt; --project --work#59; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
    Container(i_n_role_st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  }
  Deployment_Node(b_n_fs, "~/.game-studio", "APFS") {
    ContainerDb(i_n_fs_st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
    ContainerDb(i_n_fs_st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
    ContainerDb(i_n_fs_st_home, "Studio home", "Directory ~/.game-studio (GAME_STUDIO_HOME)", "Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it.")
  }
  Deployment_Node(b_n_proj, "Project workdirs", "APFS + git") {
    ContainerDb(i_n_proj_st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
  }
  Deployment_Node(b_n_cc, "Claude Code / Codex config", "~/.claude, ~/.codex [ASSUMPTION]") {
    Container(i_n_cc_st_plugin, "game-studio plugin", "Claude Code plugin format (plugins/game-studio)", "14 skills, 7 gs-* agents, hooks, templates (apple, swift, godot, project) loaded by Claude Code#59; mirrored to Codex.")
    Container(i_n_cc_st_gs, "gs scripts", "python3 / bash", "Plugin helpers: gstate.py state, build, notarize, uploads.")
    ContainerDb(i_n_cc_st_gsstate, "Plugin state", "JSON file .game/state.json", "Plugin-side project state, separate from studio.db (loose end 9).")
    Container(i_n_cc_st_instcodex, "Codex sync", "install_codex.py + studio aimem", "Keeps Claude Code and Codex in sync: installs the plugin's skills/agents and shared memory into Codex.")
  }
  Deployment_Node(b_n_tools, "Developer tools", "Xcode.app, VS Code, github-mcp-server") {
    System_Ext(i_n_tools_x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets#59; Xcode's MCP bridge exposes xcode_* tools.")
    System_Ext(i_n_tools_x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
    System_Ext(i_n_tools_x_ghmcp, "github-mcp-server", "GitHub's MCP server#59; provides github_* tools (issues, PRs, actions, releases).")
  }
}
Deployment_Node(b_n_dev, "iPhone / iPad", "iOS / iPadOS") {
  System_Ext(i_n_dev_x_devices, "Test devices", "Real devices used by DeviceRun for acceptance proof (no agent involved).")
}
Deployment_Node(b_n_cloud, "Internet SaaS", "HTTPS") {
  Deployment_Node(b_n_llm, "Model provider clouds", "Anthropic / OpenAI / Google") {
    System_Ext(i_n_llm_x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call#59; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
  }
  Deployment_Node(b_n_gh, "GitHub", "github.com") {
    System_Ext(i_n_gh_x_github, "GitHub", "Hosts both repos#59; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
  }
  Deployment_Node(b_n_store, "Distribution", "App Store Connect, Steam") {
    System_Ext(i_n_store_x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected#59; Release.execute uses a service simulator for soak.")
    System_Ext(i_n_store_x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
  }
}
Rel(i_n_agent_x_claude, i_n_llm_x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(i_n_agent_x_codex, i_n_llm_x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(i_n_agent_x_gemini, i_n_llm_x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(i_n_tools_x_xcode, i_n_dev_x_devices, "Installs and launches builds", "devicectl / USB or network")
Rel(i_n_tools_x_ghmcp, i_n_gh_x_github, "Calls GitHub API", "HTTPS REST/GraphQL")
Rel(i_n_agent_x_claude, i_n_cli_st_cli, "Calls owner tools (game-studio MCP) [ASSUMPTION: served by studio CLI]", "MCP JSON-RPC stdio")
Rel(i_n_app_st_app, i_n_app_st_core, "Calls in-process", "Swift")
Rel(i_n_app_st_app, i_n_cli_st_core, "Calls in-process", "Swift")
Rel(i_n_app_st_app, i_n_role_st_core, "Calls in-process", "Swift")
Rel(i_n_cli_st_cli, i_n_app_st_core, "Calls in-process", "Swift")
Rel(i_n_cli_st_cli, i_n_cli_st_core, "Calls in-process", "Swift")
Rel(i_n_cli_st_cli, i_n_role_st_core, "Calls in-process", "Swift")
Rel(i_n_role_st_rolemcp, i_n_app_st_core, "Hosts role MCPServer from", "Swift")
Rel(i_n_role_st_rolemcp, i_n_cli_st_core, "Hosts role MCPServer from", "Swift")
Rel(i_n_role_st_rolemcp, i_n_role_st_core, "Hosts role MCPServer from", "Swift")
Rel(i_n_app_st_core, i_n_fs_st_db, "Reads/writes work, wf, steps, spans, audit, evidence, approvals, leases", "SQLite WAL")
Rel(i_n_cli_st_core, i_n_fs_st_db, "Reads/writes work, wf, steps, spans, audit, evidence, approvals, leases", "SQLite WAL")
Rel(i_n_role_st_core, i_n_fs_st_db, "Reads/writes work, wf, steps, spans, audit, evidence, approvals, leases", "SQLite WAL")
Rel(i_n_app_st_core, i_n_fs_st_caps, "Writes and reads capture artifacts", "JSON files")
Rel(i_n_cli_st_core, i_n_fs_st_caps, "Writes and reads capture artifacts", "JSON files")
Rel(i_n_role_st_core, i_n_fs_st_caps, "Writes and reads capture artifacts", "JSON files")
Rel(i_n_app_st_core, i_n_fs_st_home, "Reads config and locates state", "filesystem, GAME_STUDIO_HOME")
Rel(i_n_cli_st_core, i_n_fs_st_home, "Reads config and locates state", "filesystem, GAME_STUDIO_HOME")
Rel(i_n_role_st_core, i_n_fs_st_home, "Reads config and locates state", "filesystem, GAME_STUDIO_HOME")
Rel(i_n_app_st_core, i_n_proj_st_repo, "Creates work branches, commits with trailers", "git")
Rel(i_n_cli_st_core, i_n_proj_st_repo, "Creates work branches, commits with trailers", "git")
Rel(i_n_role_st_core, i_n_proj_st_repo, "Creates work branches, commits with trailers", "git")
Rel(i_n_app_st_core, i_n_agent_x_claude, "Spawns agent turn", "child process, stream-json (async)")
Rel(i_n_cli_st_core, i_n_agent_x_claude, "Spawns agent turn", "child process, stream-json (async)")
Rel(i_n_role_st_core, i_n_agent_x_claude, "Spawns agent turn", "child process, stream-json (async)")
Rel(i_n_app_st_core, i_n_agent_x_codex, "Spawns agent turn", "child process (async)")
Rel(i_n_cli_st_core, i_n_agent_x_codex, "Spawns agent turn", "child process (async)")
Rel(i_n_role_st_core, i_n_agent_x_codex, "Spawns agent turn", "child process (async)")
Rel(i_n_app_st_core, i_n_agent_x_gemini, "Spawns agent turn", "child process (async)")
Rel(i_n_cli_st_core, i_n_agent_x_gemini, "Spawns agent turn", "child process (async)")
Rel(i_n_role_st_core, i_n_agent_x_gemini, "Spawns agent turn", "child process (async)")
Rel(i_n_agent_x_claude, i_n_role_st_rolemcp, "Launches (Providers.mcpCommand) and calls role tools", "MCP JSON-RPC stdio")
Rel(i_n_agent_x_codex, i_n_role_st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(i_n_agent_x_gemini, i_n_role_st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(i_n_role_st_rolemcp, i_n_proj_st_repo, "Writes files, runs commands and builds in write scope", "filesystem, pty")
Rel(i_n_role_st_rolemcp, i_n_fs_st_db, "Audits tool calls#59; rag_search#59; records", "SQLite WAL")
Rel(i_n_role_st_rolemcp, i_n_tools_x_xcode, "apple_build/test/install_launch#59; xcode_* via mcpbridge", "xcodebuild/simctl/devicectl#59; MCP stdio")
Rel(i_n_role_st_rolemcp, i_n_tools_x_vscode, "vscode_* tools", "MCP")
Rel(i_n_role_st_rolemcp, i_n_tools_x_ghmcp, "github_* tools", "MCP stdio")
Rel(i_n_app_st_core, i_n_tools_x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(i_n_cli_st_core, i_n_tools_x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(i_n_role_st_core, i_n_tools_x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(i_n_app_st_core, i_n_store_x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION] (async)")
Rel(i_n_cli_st_core, i_n_store_x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION] (async)")
Rel(i_n_role_st_core, i_n_store_x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION] (async)")
Rel(i_n_app_st_core, i_n_store_x_steam, "Release.execute", "Steamworks [ASSUMPTION] (async)")
Rel(i_n_cli_st_core, i_n_store_x_steam, "Release.execute", "Steamworks [ASSUMPTION] (async)")
Rel(i_n_role_st_core, i_n_store_x_steam, "Release.execute", "Steamworks [ASSUMPTION] (async)")
Rel(i_n_agent_x_claude, i_n_cc_st_plugin, "Loads skills, agents, hooks", "Claude Code plugin")
Rel(i_n_cc_st_plugin, i_n_cc_st_gs, "Runs helper scripts", "python3 / bash")
Rel(i_n_cc_st_gs, i_n_cc_st_gsstate, "Reads/writes plugin state", "JSON file")
Rel(i_n_cc_st_gs, i_n_tools_x_xcode, "Builds and notarizes", "xcodebuild/notarytool [ASSUMPTION]")
Rel(i_n_cc_st_instcodex, i_n_agent_x_codex, "Installs plugin skills/agents and shared memory", "python3, file copy")
Rel(i_n_agent_x_claude, n_n_kc, "Reads provider sign-in", "Keychain / file [ASSUMPTION]")
Rel(i_n_agent_x_codex, n_n_kc, "Reads provider sign-in", "Keychain / file [ASSUMPTION]")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```

## 6 · Deployment · CI · SwilChain on GitHub Actions

Key: plain macro = in scope; `_Ext` = outside this view's scope or external; `Deployment_Node` = deployment node (×N = identical nodes); relationships read `label` [technology]; `(async)` = asynchronous.

```mermaid
C4Deployment
title 6 · Deployment · CI · SwilChain on GitHub Actions
Deployment_Node(n_gh_rel, "GitHub Releases", "github.com")
Deployment_Node(b_gha, "GitHub Actions", "GitHub-hosted macOS runners") {
  Deployment_Node(b_r14, "macOS runner", "macOS 14+ [ASSUMPTION: exact image]") {
    Container_Ext(i_r14_sc_ci, "ci.sh", "bash (.github/ci.sh)", "build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26.")
    Container_Ext(i_r14_sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
    Container_Ext(i_r14_sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products#59; proves the public API works without @testable or SPI.")
    Container_Ext(i_r14_sc_examples, "Examples", "SwiftPM executable target", "7 runnable examples: Chat, Declarative, RAG, MCP, A2A, ToolAgent, BuildLogDiagnostics.")
    Container_Ext(i_r14_sc_docc, "DocC archives", "DocC", "[ASSUMPTION] 13 documentation archives, one per product, built by CI#59; publication target not drawn.")
    Container_Ext(i_r14_sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore#59; providers and integrations are separate products.")
  }
  Deployment_Node(b_r26, "macOS 26 runner", "macOS 26") {
    Container_Ext(i_r26_sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
  }
}
Rel(i_r14_sc_examples, i_r14_sc_lib, "Imports products", "Swift import")
Rel(i_r14_sc_tests, i_r14_sc_lib, "Tests every target#59; FrameworkRulesTests", "swift test")
Rel(i_r26_sc_tests, i_r14_sc_lib, "Tests every target#59; FrameworkRulesTests", "swift test")
Rel(i_r14_sc_tests, i_r14_sc_examples, "Runs examples as tests", "SwiftPM dependency")
Rel(i_r26_sc_tests, i_r14_sc_examples, "Runs examples as tests", "SwiftPM dependency")
Rel(i_r14_sc_consumer, i_r14_sc_lib, "Plain import (all 13)", "SwiftPM path dependency")
Rel(i_r14_sc_ci, i_r14_sc_tests, "build -warnings-as-errors, swift test", "bash, swift")
Rel(i_r14_sc_ci, i_r26_sc_tests, "build -warnings-as-errors, swift test", "bash, swift")
Rel(i_r14_sc_ci, i_r14_sc_consumer, "Builds plain-import client", "swift build")
Rel(i_r14_sc_ci, i_r14_sc_docc, "Builds 13 DocC archives", "swift package / docc")
Rel(i_r14_sc_ci, n_gh_rel, "Publishes release after tagged CI passes", "GitHub API (async)")
UpdateLayoutConfig($c4ShapeInRow="4", $c4BoundaryInRow="1")
```
