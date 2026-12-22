# SwilChain + azarga Studio — C4 model

azarga Studio is a local, owner-supervised studio that turns queued work items (product, feature, fix, release, qa, small fix) into verified, owner-approved releases. A scheduler drains work, a checkpointed 16-node StateGraph pipeline (research → decide → plan → build → verify → qa → acceptance_gate → package → gate → release, with bounded debug, quick_fix, device/audit proof and give_up/qa_unresolved exits) orchestrates each item, and every agent step is delegated to a Claude, Codex or Gemini CLI that may only act through a role-scoped MCP server. The orchestrator, not the agents, runs checks, commits, records evidence, requests digest-bound approvals and releases. SwilChain is the Swift framework underneath: 13 library products (core protocols, backends, tools, MCP, A2A, HTTP, RAG, memory, tracing, SQLite store, embeddings, Foundation Models); Studio imports 12 of them pinned at exact 0.4.0. Source: docs/architecture/swilchain-azarga-architecture.excalidraw (verified 2026-12-01: swilchain 38ce7cf = 0.4.0, azarga 986ffc3).

> Generated from the C4 model stored in its Excalidraw diagram. Change the model with update_c4_model and regenerate this file with get_c4_model (format document); edits made here are not read back.

## Contents

- [Views](#views)
- [Element catalog](#element-catalog)
- [Relationship catalog](#relationship-catalog)
- [Dynamic views](#dynamic-views)
- [Deployment](#deployment)
- [Assumptions](#assumptions)
- [Architecture decisions](#architecture-decisions)
- [Risks and gaps](#risks-and-gaps)
- [Notes](#notes)
- [Appendix A · Structurizr DSL](#appendix-a--structurizr-dsl)
- [Appendix B · C4-PlantUML](#appendix-b--c4-plantuml)

## Views

### 1 · System context · azarga Studio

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

### 2 · Containers · azarga Studio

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

### 3 · Components · StudioCore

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

### 4 · Code · Workflow / ProductPipeline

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

### 4 · Code · Experts / Models / Adaptive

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

### 4 · Code · Providers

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

### 4 · Code · Captures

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

### 1 · System context · SwilChain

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

### 2 · Containers · SwilChain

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

### 3 · Components · SwilChain libraries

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

### 4 · Code · SwilChainCore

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

### 4 · Code · SwilChainStore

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

### 4 · Code · SwilChainTrace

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

### 4 · Code · SwilChainBackends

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

### 4 · Code · SwilChainAgents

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

### 0 · System landscape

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

### 5 · Dynamic · D1 · Queue and schedule a work item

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

### 5 · Dynamic · D2 · Anatomy of one agent step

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

### 5 · Dynamic · D3 · Failure and retry paths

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

### 5 · Dynamic · D4 · Acceptance, owner gate and release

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

### 5 · Dynamic · D5 · Explain a run from recorded evidence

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

### 5 · Dynamic · D6 · SwilChain CI verification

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

### 6 · Deployment · Production · Owner's Mac (local only)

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

### 6 · Deployment · CI · SwilChain on GitHub Actions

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

## Element catalog

| ID | Name | Level | Type | Technology | Description | Owner | Group | Tags | Properties |
|---|---|---|---|---|---|---|---|---|---|
| `owner` | Owner | 1 · Context | Person | — | Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain. | azarga | — | — | — |
| `extdev` | Framework consumer | 1 · Context | Person | — | [ASSUMPTION] Any Swift developer who imports the public SwilChain package into their own macOS app. Not drawn in the source diagram; implied by the public repo and the plain-import consumer check. | Third party | — | — | — |
| `studio` | azarga Studio | 1 · Context | Software System | Swift 6, SwiftUI, macOS 14+ | Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server. | azarga (0123azhar/azarga, studio/app) | — | — | pin: SwilChain exact 0.4.0; size: StudioCore 16.1k loc / 71 files; StudioApp 7.2k loc / 10 files; verified: azarga 986ffc3, 2026-12-01 |
| `swilchain` | SwilChain | 1 · Context | Software System | Swift 6, SwiftPM, macOS 14+ | Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies; Studio is its first client.<br>[Link](https://github.com/0123azhar/swilchain-public) | SwilChain maintainers (0123azhar) | — | — | products: 13 library products; version: 0.4.0 (tag = 38ce7cf) |
| `x_claude` | Claude Code CLI | 1 · Context | Software System (external) | claude -p --output-format stream-json | Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions. | Anthropic | — | — | — |
| `x_codex` | Codex CLI | 1 · Context | Software System (external) | codex exec / app-server | OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py. | OpenAI | — | — | — |
| `x_gemini` | Gemini CLI | 1 · Context | Software System (external) | gemini CLI | Google's agent CLI, third provider for agent steps. | Google | — | — | — |
| `x_llmapi` | Model provider APIs | 1 · Context | Software System (external) | HTTPS | [ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram. | Anthropic / OpenAI / Google | — | — | — |
| `x_fm` | Apple Foundation Models | 1 · Context | Software System (external) | FoundationModels framework, macOS 26 | On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it. | Apple | — | — | — |
| `x_xcode` | Xcode toolchain | 1 · Context | Software System (external) | xcodebuild, simctl, devicectl, Xcode mcpbridge | Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools. | Apple | — | — | — |
| `x_devices` | Test devices | 1 · Context | Software System (external) | iPhone / iPad / this Mac | Real devices used by DeviceRun for acceptance proof (no agent involved). | Owner | — | — | — |
| `x_vscode` | VS Code + studio-mcp extension | 1 · Context | Software System (external) | VS Code, studio-mcp .vsix | Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP. | Microsoft (editor); azarga (extension) | — | — | — |
| `x_ghmcp` | github-mcp-server | 1 · Context | Software System (external) | MCP stdio server | GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases). | GitHub | — | — | — |
| `x_github` | GitHub | 1 · Context | Software System (external) | github.com, REST API, Actions | Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags. | GitHub | — | — | — |
| `x_asc` | App Store Connect | 1 · Context | Software System (external) | Apple ASC API [ASSUMPTION] | Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak. | Apple | — | — | — |
| `x_steam` | Steam | 1 · Context | Software System (external) | Steamworks [ASSUMPTION] | Release target for desktop games (drawn with App Store Connect). | Valve | — | — | — |
| `x_a2a` | Remote A2A client | 1 · Context | Software System (external) | A2A JSON-RPC over HTTP | [ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn. | Unknown | — | — | — |
| `st_app` | Studio App | 2 · Container | Container in `studio` | SwiftUI macOS app | Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files. | — | Studio executables | — | auth: local user session; runtime: macOS 14+ process; scaling: single instance; statefulness: stateless UI; state in studio.db |
| `st_cli` | studio CLI | 2 · Container | Container in `studio` | Swift executable (CLI.swift, 692 loc) | Command surface: run --drain [--wait-quota], approve <code>, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit. | — | Studio executables | — | runtime: macOS process, launched by owner or agent CLI; statefulness: stateless; state in studio.db |
| `st_rolemcp` | Role MCP server | 2 · Container | Container in `studio` | studio mcp --role <role> --project --work; MCP JSON-RPC stdio | Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args. | — | Studio executables | — | auth: role allow-list + write scope; interface: MCP tools: file_*, term_*, web_*, rag_search, repo_*, failure_record, decision_record, release_manifest, apple_build/test/install_launch, project_check, ui_*, xcode_*, github_*, vscode_*; lifetime: one per agent step |
| `st_core` | StudioCore | 2 · Container | Container in `studio` | Swift 6 library (16.1k loc, 71 files) | All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)). | — | — | — | composition: static singletons Wiring and Config; state selector: GAME_STUDIO_HOME env var |
| `st_db` | studio.db | 2 · Container | Container, data store in `studio` | SQLite (WAL) via SwilChainStore SQLiteDatabase | System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors). | — | Studio home (~/.game-studio) | — | data owned: all Studio run state; encryption at rest: none known [ASSUMPTION: relies on FileVault]; retention: not stated |
| `st_caps` | Capture artifacts | 2 · Container | Container, data store in `studio` | JSON files: captures/work-N/step-M.json + .meta.json | Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item. | — | Studio home (~/.game-studio) | — | bounded: 20 per work item; privacy: opt-in, redacted |
| `st_home` | Studio home | 2 · Container | Container, data store in `studio` | Directory ~/.game-studio (GAME_STUDIO_HOME) | Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it. | — | Studio home (~/.game-studio) | — | selected by: GAME_STUDIO_HOME |
| `st_repo` | Project workdir | 2 · Container | Container, data store in `studio` | git working tree | The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope. | — | Owner projects | — | owner: Owner |
| `st_plugin` | game-studio plugin | 2 · Container | Container in `studio` | Claude Code plugin format (plugins/game-studio) | 14 skills, 7 gs-* agents, hooks, templates (apple, swift, godot, project) loaded by Claude Code; mirrored to Codex. | — | game-studio plugin | — | — |
| `st_gs` | gs scripts | 2 · Container | Container in `studio` | python3 / bash | Plugin helpers: gstate.py state, build, notarize, uploads. | — | game-studio plugin | — | — |
| `st_gsstate` | Plugin state | 2 · Container | Container, data store in `studio` | JSON file .game/state.json | Plugin-side project state, separate from studio.db (loose end 9). | — | game-studio plugin | — | — |
| `st_instcodex` | Codex sync | 2 · Container | Container in `studio` | install_codex.py + studio aimem | Keeps Claude Code and Codex in sync: installs the plugin's skills/agents and shared memory into Codex. | — | game-studio plugin | — | — |
| `wiring` | Wiring | 3 · Component | Component in `st_core` | Wiring.swift | Composition root: the only place framework objects meet Config and DB. Builds A2AServer, KVTaskStore, EmbedderLoader, StudioBackendHost, Sandbox, WebTools, SQLiteRetriever, FilterChain, WebDocumentLoader, Blackboard, KVConversationMemory, RetrieverMemory, SQLiteTracer. | — | Composition & scheduling | — | — |
| `sched` | Scheduler + Quota | 3 · Component | Component in `st_core` | Scheduler.swift on SwilChain FairScheduler | run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:<project> (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings. | — | Composition & scheduling | — | — |
| `workflow` | Workflow / ProductPipeline | 3 · Component | Component in `st_core` | Workflow.swift (988 loc), ProductPipeline.swift | Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents. | — | Composition & scheduling | — | — |
| `experts` | Experts / Models / Adaptive | 3 · Component | Component in `st_core` | Experts.swift | Experts.dispatch: deterministic router for specialist, provider and tier; builds the prompt; records steps; validates typed output against a strict schema; fails over or tiers up; Experts.control handles owner pause/cancel. | — | Agent dispatch | — | — |
| `providers` | Providers | 3 · Component | Component in `st_core` | Providers.swift | Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends; Providers.get(p).run(RunSpec); Providers.mcpCommand launches the role MCP server. | — | Agent dispatch | — | — |
| `mcpserver` | MCPServer | 3 · Component | Component in `st_core` | MCPServer.swift on SwilChain MCPToolServer | One role server per run (research / planning / engineer / qa / release); role allow-lists, write-scope checks, audited tool calls. | — | Agent dispatch | — | — |
| `agenttools` | AgentTools | 3 · Component | Component in `st_core` | AgentTools.swift on SwilChainTools | file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools); rag_search, repo_*, record tools; apple_* and ui_* produce evidence. | — | Agent dispatch | — | — |
| `bridges` | MCP bridges | 3 · Component | Component in `st_core` | XcodeMCP, VSCodeMCP, GitHubMCP (StdioMCP client) | Proxy xcode_*, vscode_*, github_* tools from external MCP servers into the role server. | — | Agent dispatch | — | — |
| `ownerside` | Owner access | 3 · Component | Component in `st_core` | OwnerMCP, StudioAgent, ChatBot, A2A, Remote | Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server; inserts work rows. | — | Owner & remote access | — | — |
| `dbmod` | DB | 3 · Component | Component in `st_core` | DB.swift on SQLiteDatabase | Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing. | — | Records & evidence | — | — |
| `approvals` | Approvals & Release | 3 · Component | Component in `st_core` | Approvals, Release, Notify, AppStoreConnect | Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications. | — | Records & evidence | — | — |
| `proof` | Proof & verification | 3 · Component | Component in `st_core` | Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification | Proof ledger per acceptance criterion vs candidate sha; runChecks (Apple.build/test or owner Checks.run) -> evidence rows; DeviceRun on real devices; Learn classifier + routing labels; QA findings. | — | Records & evidence | — | — |
| `board` | Board & knowledge | 3 · Component | Component in `st_core` | Board, Rag, Lessons, Embed | Git-blob-bound notes (Blackboard), RAG index, Lessons (RetrieverMemory over RAG), embeddings. | — | Records & evidence | — | — |
| `captures` | Captures | 3 · Component | Component in `st_core` | Captures, CaptureFixture, CaptureLive | Opt-in CaptureSession per step (begin/finish -> CaptureArtifact); CaptureLive serves captures on 127.0.0.1 with a bearer token. | — | Diagnostics | — | — |
| `diag` | Diagnostics | 3 · Component | Component in `st_core` | Diag (948 loc), Diagnose, RunDump, Replay, Soak | Reads the same records (studio.db, captures) to explain runs: studio diag, diagnose_work, run dumps, replay, soak tests. | — | Diagnostics | — | — |
| `misc` | Project ops | 3 · Component | Component in `st_core` | Projects, Git, Apple, Simulator, Sync, AIMem, Setup, Restore | Project registry, Git.commit with Studio-Work/Studio-Node trailers (revert partial edits on blocked fix), Apple build/test, simulator control, sync, shared memory, setup, restore points. | — | Project ops | — | — |
| `cx_pipeline` | ProductPipeline | 4 · Code | Code in `workflow` | Swift enum/struct | Declares the 16 nodes, their routes and entry(kind); runs on StateGraph.<br>Members: +routes: [String: Set<String>]  // 16 nodes; +entry(kind) -> node; +run(workId)  // Workflow.run | — | — | — | — |
| `cx_dispatch` | Experts | 4 · Code | Code in `experts` | Swift | Per-step agent dispatch (lane 4 of the diagram).<br>Members: +static dispatch(workId, node, kind, title, instructions, model, ...) -> typed JSON; -route() // Models.choice, Quota, Router.best/route; -checkBudget(); +control(workId)  // pause/cancel | — | — | — | — |
| `cx_captures` | Captures | 4 · Code | Code in `captures` | Swift | Opt-in capture lifecycle per step.<br>Members: +begin(step) -> CaptureSession?; +finish(session) -> CaptureArtifact; newest 20 per work item | — | — | — | — |
| `cx_host` | StudioBackendHost | 4 · Code | Code in `providers` | Swift | Studio's BackendHost: binaries, settings, native tools, role MCP launch, cancellation.<br>Members: +binary(backend) -> String; +mcpCommand(role, project, run, actor) -> MCPLaunch; +isCancelled(run) throws -> Bool | — | — | — | — |
| `sc_lib` | SwilChain libraries | 2 · Container | Container in `swilchain` | 13 SwiftPM library products, Swift 6 | The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore; providers and integrations are separate products. | — | — | — | deployable: no; linked into the client binary; deps: none third-party; SwilChainStore links system sqlite3 |
| `sc_examples` | Examples | 2 · Container | Container in `swilchain` | SwiftPM executable target | 7 runnable examples: Chat, Declarative, RAG, MCP, A2A, ToolAgent, BuildLogDiagnostics. | — | Verification | — | — |
| `sc_tests` | SwilChainTests | 2 · Container | Container in `swilchain` | SwiftPM test target | Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph). | — | Verification | — | — |
| `sc_consumer` | Tests/Consumer | 2 · Container | Container in `swilchain` | Separate SwiftPM package | Plain-import smoke client of all 13 products; proves the public API works without @testable or SPI. | — | Verification | — | — |
| `sc_ci` | ci.sh | 2 · Container | Container in `swilchain` | bash (.github/ci.sh) | build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26. | — | Verification | — | — |
| `sc_docc` | DocC archives | 2 · Container | Container in `swilchain` | DocC | [ASSUMPTION] 13 documentation archives, one per product, built by CI; publication target not drawn. | — | Verification | — | — |
| `sc_core` | SwilChainCore | 3 · Component | Component in `sc_lib` | Swift (4818 loc, 20 files) | Protocols and value types, zero dependencies: LLM, Tool, Retriever, Memory, KeyValueStore, Tracer, Checkpointer, middleware, guardrails, AgentBuilder DSL, Capture. | — | Foundation | — | — |
| `sc_store` | SwilChainStore | 3 · Component | Component in `sc_lib` | Swift (271 loc), system sqlite3 | SQLiteDatabase and SQLiteCheckpointer. | — | Foundation | — | — |
| `sc_trace` | SwilChainTrace | 3 · Component | Component in `sc_lib` | Swift (397 loc) | SQLiteTracer, OSLogTracer, OpenTelemetryTracer. | — | Runtime | — | — |
| `sc_backends` | SwilChainBackends | 3 · Component | Component in `sc_lib` | Swift (1028 loc) | ClaudeCode / Codex / Gemini / Sim backends, RetryingBackend, BackendHost, CLIStream (child-process stream parsing). | — | Providers | — | — |
| `sc_tools` | SwilChainTools | 3 · Component | Component in `sc_lib` | Swift (1211 loc) | ToolRegistry, Sandbox (macOS sandbox), AgentFiles, AgentTerm (pty), WebTools. | — | Runtime | — | — |
| `sc_http` | SwilChainHTTP | 3 · Component | Component in `sc_lib` | Swift (545 loc) | HTTPServer, HTTPLLM, CompletionFrames. | — | Integrations | — | — |
| `sc_mcp` | SwilChainMCP | 3 · Component | Component in `sc_lib` | Swift (605 loc), JSON-RPC over stdio/HTTP | MCPServer, MCPClient, MCPToolServer. | — | Integrations | — | — |
| `sc_a2a` | SwilChainA2A | 3 · Component | Component in `sc_lib` | Swift (792 loc) | A2AServer, A2AClient, RemoteAgent, KVTaskStore (bounded retention). | — | Integrations | — | — |
| `sc_agents` | SwilChainAgents | 3 · Component | Component in `sc_lib` | Swift (1451 loc) | ToolAgent, BackendAgent, StateGraph, Router, SubAgent, FairScheduler, TurnCapture. | — | Runtime | — | — |
| `sc_rag` | SwilChainRAG | 3 · Component | Component in `sc_lib` | Swift (628 loc), SQLite FTS5 | SQLiteRetriever (FTS5 + vector fusion), filters, chunkers, WebDocumentLoader. | — | Runtime | — | — |
| `sc_memory` | SwilChainMemory | 3 · Component | Component in `sc_lib` | Swift (439 loc) | Blackboard, KVConversationMemory, RetrieverMemory. | — | Runtime | — | — |
| `sc_embed` | SwilChainEmbed | 3 · Component | Component in `sc_lib` | Swift (142 loc), CoreML | CoreMLEmbedder, EmbedderLoader. | — | Providers | — | — |
| `sc_fm` | SwilChainFoundationModels | 3 · Component | Component in `sc_lib` | Swift (228 loc), macOS 26 only | FoundationModelsLLM. Not used by Studio. | — | Providers | — | — |
| `cd_llm` | LLM | 4 · Code | Code in `sc_core` | Swift protocol | Model abstraction; with Message, CompletionRequest/Event, Usage, StopReason.<br>Members: +id: String; +complete(CompletionRequest) async throws -> Completion; +stream(CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error> | — | — | — | — |
| `cd_tool` | Tool | 4 · Code | Code in `sc_core` | Swift protocol | Tool abstraction; TypedTool derives schemas from typed args; ToolDispatch, ToolRetryPolicy, RetryableToolError.<br>Members: +name: String; +inputSchema: JSONSchema; +hints: ToolHints; +call(JSON) async throws -> String | — | — | — | — |
| `cd_ret` | Retriever / Memory | 4 · Code | Code in `sc_core` | Swift protocols | Retriever, Embedder, DocumentIndex, Memory, ChatSession.<br>Members: +search(RetrievalQuery) async throws -> [Document]; +embed(text, query) async -> [Float]?; +remember(MemoryItem) async throws -> String; +recall(query, scope, k, maxChars) async throws -> [MemoryItem] | — | — | — | — |
| `cd_ckpt` | Checkpointer | 4 · Code | Code in `sc_core` | Swift protocol | Persists StateGraph checkpoints per thread.<br>Members: +load(thread) async throws -> Checkpoint?; +save(thread, Checkpoint) async throws | — | — | — | — |
| `cd_tracer` | Tracer | 4 · Code | Code in `sc_core` | Swift protocol | Span API; with KeyValueStore and Auditor storage protocols.<br>Members: +openSpan(kind, name, attrs, parent, started) async -> Int; +closeSpan(id, SpanEnd) async; Auditor.record(event, actor, scope, run, ref, data); KeyValueStore.get/set(key) | — | — | — | — |
| `cd_mw` | AgentMiddleware | 4 · Code | Code in `sc_core` | Swift protocol | Explicit hooks; with Hooks, Guardrail, RetryPolicy, ErrorRecovery.<br>Members: +beforeLLM / afterLLM; +beforeTool / afterTool; +onError(error, attempt, ctx) -> ErrorRecovery; +onToolFailure(failure, ctx) -> ToolRetryDecision; Guardrail.check(check, ctx) -> GuardrailVerdict | — | — | — | — |
| `cd_build` | AgentBuilder DSL | 4 · Code | Code in `sc_core` | Swift result builder | Declarative assembly; with MockLLM, Redactor, JSON, OutputModel.<br>Members: @resultBuilder AgentBuilder; MockLLM (scripted model); Redactor; OutputModel (typed output) | — | — | — | — |
| `cd_cap` | CaptureSession | 4 · Code | Code in `sc_core` | Swift final class (0.4.0) | Opt-in, bounded, private capture; produces CaptureArtifact with events, causal links (CaptureLink/CaptureWhy), retries, cost; CaptureExpectations for tests.<br>Members: CaptureLimits / CapturePrivacy; CaptureEvent(id), CaptureLink, CaptureWhy; -> CaptureArtifact (Codable); CaptureExpectations | — | — | — | — |
| `cd_agent` | Agent | 4 · Code | Code in `sc_agents` | Swift protocol | Agent contract.<br>Members: +name: String; +respond(AgentInput) async throws -> AgentOutput; +stream(AgentInput) -> AsyncThrowingStream<AgentEvent, Error> | — | — | — | — |
| `cd_toolagent` | ToolAgent | 4 · Code | Code in `sc_agents` | Swift actor | LLM + tool loop agent (Studio uses it only in a fixture).<br>Members: +respond(AgentInput); +stream(AgentInput) | — | — | — | — |
| `cd_graph` | StateGraph | 4 · Code | Code in `sc_agents` | Swift final class | Checkpointed node graph; an unlisted route stops the run.<br>Members: +init(nodes, asyncNodes, routes); +start(thread, initial) -> Checkpoint; +run(thread, from, attrs) -> JSON; +resume(thread, initial, attrs) -> JSON | — | — | — | — |
| `cd_router` | Router | 4 · Code | Code in `sc_agents` | Swift enum + RouterAgent actor | Scores and picks a candidate (chosen, scores, skipped).<br>Members: +best(...) / route(...); RouteVerdict; RouterAgent(name, agents, judge) | — | — | — | — |
| `cd_fair` | FairScheduler | 4 · Code | Code in `sc_agents` | Swift actor | Fair parallel job runner with per-group fairness.<br>Members: +init(maxParallel, threadPrefix, stackSize); +pick(n, from: [Job], claim) -> [Job]; +start(Job, body); +reap() -> Int | — | — | — | — |
| `cd_backend` | AgentBackend | 4 · Code | Code in `sc_backends` | Swift protocol | Runs one agent turn through an external CLI.<br>Members: +name: String; +run(RunSpec, onSession) async throws -> RunResult | — | — | — | — |
| `cd_host` | BackendHost | 4 · Code | Code in `sc_backends` | Swift protocol | Client-injected configuration for backends.<br>Members: +binary(backend) -> String; +settings(backend) -> BackendSettings; +nativeTools(RunSpec) -> Set<String>; +mcpCommand(role, project, run, actor) -> MCPLaunch; +extraMCPServers() -> [JSON]; +isCancelled(run) throws -> Bool | — | — | — | — |
| `cd_retry` | RetryingBackend | 4 · Code | Code in `sc_backends` | Swift struct | Wraps an inner backend with retry policy.<br>Members: +init(inner: SyncAgentBackend, host: BackendHost); +run(RunSpec, onSession) async throws -> RunResult | — | — | — | — |
| `cd_clib` | CLI backends | 4 · Code | Code in `sc_backends` | ClaudeCodeBackend, CodexBackend, GeminiBackend | Spawn the CLI and parse its stream via CLIStream.<br>Members: +run(RunSpec, onSession) -> RunResult | — | — | — | — |
| `cd_sqlite` | SQLiteDatabase | 4 · Code | Code in `sc_store` | Swift class over sqlite3 | WAL database used for studio.db.<br>Members: +exec / query(sql, params) | — | — | — | — |
| `cd_sqlckpt` | SQLiteCheckpointer | 4 · Code | Code in `sc_store` | Swift | Checkpointer stored in SQLite (wf table).<br>Members: +load(thread); +save(thread, checkpoint) | — | — | — | — |
| `cd_sqltracer` | SQLiteTracer | 4 · Code | Code in `sc_trace` | Swift | Tracer writing spans to SQLite.<br>Members: +openSpan(...); +closeSpan(...) | — | — | — | — |

## Relationship catalog

| Source | Destination | Description | Technology | Interaction | Level | Properties |
|---|---|---|---|---|---|---|
| Owner (`owner`) | azarga Studio (`studio`) | Queues work, approves releases, inspects runs | SwiftUI app / studio CLI / owner MCP | Sync | 1 | — |
| azarga Studio (`studio`) | Owner (`owner`) | Sends approval requests and failure notices | Notify (macOS notification [ASSUMPTION]) | Async | 1 | — |
| Owner (`owner`) | Claude Code CLI (`x_claude`) | Works with the game-studio plugin and owner tools | Claude Code session | Sync | 1 | — |
| Framework consumer (`extdev`) | SwilChain (`swilchain`) | Imports library products | SwiftPM | Sync | 1 | — |
| azarga Studio (`studio`) | SwilChain (`swilchain`) | Built on 12 of 13 products, pinned exact 0.4.0 | SwiftPM | Sync | 1 | — |
| azarga Studio (`studio`) | Claude Code CLI (`x_claude`) | Spawns agent turns | child process, stream-json stdout | Async | 1 | — |
| azarga Studio (`studio`) | Codex CLI (`x_codex`) | Spawns agent turns; installs skills | child process (exec / app-server) | Async | 1 | — |
| azarga Studio (`studio`) | Gemini CLI (`x_gemini`) | Spawns agent turns | child process | Async | 1 | — |
| Claude Code CLI (`x_claude`) | azarga Studio (`studio`) | Calls role-scoped tools | MCP JSON-RPC over stdio | Sync | 1 | — |
| Codex CLI (`x_codex`) | azarga Studio (`studio`) | Calls role-scoped tools | MCP JSON-RPC over stdio | Sync | 1 | — |
| Gemini CLI (`x_gemini`) | azarga Studio (`studio`) | Calls role-scoped tools | MCP JSON-RPC over stdio | Sync | 1 | — |
| Claude Code CLI (`x_claude`) | Model provider APIs (`x_llmapi`) | Requests model completions | HTTPS [ASSUMPTION] | Sync | 1 | — |
| Codex CLI (`x_codex`) | Model provider APIs (`x_llmapi`) | Requests model completions | HTTPS [ASSUMPTION] | Sync | 1 | — |
| Gemini CLI (`x_gemini`) | Model provider APIs (`x_llmapi`) | Requests model completions | HTTPS [ASSUMPTION] | Sync | 1 | — |
| azarga Studio (`studio`) | Xcode toolchain (`x_xcode`) | Builds, tests, installs; proxies xcode_* tools | xcodebuild/simctl/devicectl; MCP stdio | Sync | 1 | — |
| Xcode toolchain (`x_xcode`) | Test devices (`x_devices`) | Installs and launches builds | devicectl / USB or network | Sync | 1 | — |
| azarga Studio (`studio`) | VS Code + studio-mcp extension (`x_vscode`) | Proxies vscode_* tools | MCP [ASSUMPTION: stdio] | Sync | 1 | — |
| azarga Studio (`studio`) | github-mcp-server (`x_ghmcp`) | Proxies github_* tools | MCP JSON-RPC stdio | Sync | 1 | — |
| github-mcp-server (`x_ghmcp`) | GitHub (`x_github`) | Calls GitHub API | HTTPS REST/GraphQL | Sync | 1 | — |
| azarga Studio (`studio`) | App Store Connect (`x_asc`) | Uploads approved releases (live upload not yet selected) | ASC API [ASSUMPTION] | Async | 1 | — |
| azarga Studio (`studio`) | Steam (`x_steam`) | Uploads approved releases | Steamworks [ASSUMPTION] | Async | 1 | — |
| Remote A2A client (`x_a2a`) | azarga Studio (`studio`) | Submits tasks that become work rows | A2A JSON-RPC over HTTP | Async | 1 | — |
| GitHub (`x_github`) | SwilChain (`swilchain`) | Runs CI and publishes tagged releases | GitHub Actions, macOS runners | Async | 1 | — |
| SwilChain (`swilchain`) | Apple Foundation Models (`x_fm`) | Generates on-device completions | FoundationModels (macOS 26) | Sync | 1 | — |
| Owner (`owner`) | Studio App (`st_app`) | Queues work, approves, reads diagnostics | SwiftUI | Sync | 2 | — |
| Owner (`owner`) | studio CLI (`st_cli`) | Runs run --drain, approve <code>, diag | Terminal | Sync | 2 | — |
| Claude Code CLI (`x_claude`) | studio CLI (`st_cli`) | Calls owner tools (game-studio MCP) [ASSUMPTION: served by studio CLI] | MCP JSON-RPC stdio | Sync | 2 | — |
| Remote A2A client (`x_a2a`) | studio CLI (`st_cli`) | Submits A2A tasks [ASSUMPTION: studio serve hosts Remote] | A2A JSON-RPC over HTTP | Async | 2 | — |
| Studio App (`st_app`) | StudioCore (`st_core`) | Calls in-process | Swift | Sync | 2 | — |
| studio CLI (`st_cli`) | StudioCore (`st_core`) | Calls in-process | Swift | Sync | 2 | — |
| Role MCP server (`st_rolemcp`) | StudioCore (`st_core`) | Hosts role MCPServer from | Swift | Sync | 2 | — |
| StudioCore (`st_core`) | SwilChain libraries (`sc_lib`) | Imports 12 products (@_exported, @_spi(Internal)), exact 0.4.0 | SwiftPM | Sync | 2 | — |
| StudioCore (`st_core`) | studio.db (`st_db`) | Reads/writes work, wf, steps, spans, audit, evidence, approvals, leases | SQLite WAL | Sync | 2 | — |
| StudioCore (`st_core`) | Capture artifacts (`st_caps`) | Writes and reads capture artifacts | JSON files | Sync | 2 | — |
| StudioCore (`st_core`) | Studio home (`st_home`) | Reads config and locates state | filesystem, GAME_STUDIO_HOME | Sync | 2 | — |
| StudioCore (`st_core`) | Project workdir (`st_repo`) | Creates work branches, commits with trailers | git | Sync | 2 | — |
| StudioCore (`st_core`) | Claude Code CLI (`x_claude`) | Spawns agent turn | child process, stream-json | Async | 2 | — |
| StudioCore (`st_core`) | Codex CLI (`x_codex`) | Spawns agent turn | child process | Async | 2 | — |
| StudioCore (`st_core`) | Gemini CLI (`x_gemini`) | Spawns agent turn | child process | Async | 2 | — |
| Claude Code CLI (`x_claude`) | Role MCP server (`st_rolemcp`) | Launches (Providers.mcpCommand) and calls role tools | MCP JSON-RPC stdio | Sync | 2 | — |
| Codex CLI (`x_codex`) | Role MCP server (`st_rolemcp`) | Launches and calls role tools | MCP JSON-RPC stdio | Sync | 2 | — |
| Gemini CLI (`x_gemini`) | Role MCP server (`st_rolemcp`) | Launches and calls role tools | MCP JSON-RPC stdio | Sync | 2 | — |
| Role MCP server (`st_rolemcp`) | Project workdir (`st_repo`) | Writes files, runs commands and builds in write scope | filesystem, pty | Sync | 2 | — |
| Role MCP server (`st_rolemcp`) | studio.db (`st_db`) | Audits tool calls; rag_search; records | SQLite WAL | Sync | 2 | — |
| Role MCP server (`st_rolemcp`) | Xcode toolchain (`x_xcode`) | apple_build/test/install_launch; xcode_* via mcpbridge | xcodebuild/simctl/devicectl; MCP stdio | Sync | 2 | — |
| Role MCP server (`st_rolemcp`) | VS Code + studio-mcp extension (`x_vscode`) | vscode_* tools | MCP | Sync | 2 | — |
| Role MCP server (`st_rolemcp`) | github-mcp-server (`x_ghmcp`) | github_* tools | MCP stdio | Sync | 2 | — |
| StudioCore (`st_core`) | Xcode toolchain (`x_xcode`) | Runs checks and DeviceRun | xcodebuild, simctl, devicectl | Sync | 2 | — |
| StudioCore (`st_core`) | App Store Connect (`x_asc`) | Release.execute (dry-run unless approved) | ASC API [ASSUMPTION] | Async | 2 | — |
| StudioCore (`st_core`) | Steam (`x_steam`) | Release.execute | Steamworks [ASSUMPTION] | Async | 2 | — |
| StudioCore (`st_core`) | Owner (`owner`) | Approval request + Notify | Notify | Async | 2 | — |
| Claude Code CLI (`x_claude`) | game-studio plugin (`st_plugin`) | Loads skills, agents, hooks | Claude Code plugin | Sync | 2 | — |
| game-studio plugin (`st_plugin`) | gs scripts (`st_gs`) | Runs helper scripts | python3 / bash | Sync | 2 | — |
| gs scripts (`st_gs`) | Plugin state (`st_gsstate`) | Reads/writes plugin state | JSON file | Sync | 2 | — |
| gs scripts (`st_gs`) | Xcode toolchain (`x_xcode`) | Builds and notarizes | xcodebuild/notarytool [ASSUMPTION] | Sync | 2 | — |
| Codex sync (`st_instcodex`) | Codex CLI (`x_codex`) | Installs plugin skills/agents and shared memory | python3, file copy | Sync | 2 | — |
| SwilChain libraries (`sc_lib`) | Claude Code CLI (`x_claude`) | Spawns CLI and parses stream (backends) | Process + CLIStream | Async | 2 | — |
| SwilChain libraries (`sc_lib`) | Codex CLI (`x_codex`) | Spawns CLI (backends) | Process + CLIStream | Async | 2 | — |
| SwilChain libraries (`sc_lib`) | Gemini CLI (`x_gemini`) | Spawns CLI (backends) | Process + CLIStream | Async | 2 | — |
| SwilChain libraries (`sc_lib`) | Apple Foundation Models (`x_fm`) | On-device completions (FoundationModelsLLM) | FoundationModels | Sync | 2 | — |
| SwilChain libraries (`sc_lib`) | Model provider APIs (`x_llmapi`) | HTTPLLM completions [ASSUMPTION] | HTTPS | Sync | 2 | — |
| Examples (`sc_examples`) | SwilChain libraries (`sc_lib`) | Imports products | Swift import | Sync | 2 | — |
| SwilChainTests (`sc_tests`) | SwilChain libraries (`sc_lib`) | Tests every target; FrameworkRulesTests | swift test | Sync | 2 | — |
| SwilChainTests (`sc_tests`) | Examples (`sc_examples`) | Runs examples as tests | SwiftPM dependency | Sync | 2 | — |
| Tests/Consumer (`sc_consumer`) | SwilChain libraries (`sc_lib`) | Plain import (all 13) | SwiftPM path dependency | Sync | 2 | — |
| ci.sh (`sc_ci`) | SwilChainTests (`sc_tests`) | build -warnings-as-errors, swift test | bash, swift | Sync | 2 | — |
| ci.sh (`sc_ci`) | Tests/Consumer (`sc_consumer`) | Builds plain-import client | swift build | Sync | 2 | — |
| ci.sh (`sc_ci`) | DocC archives (`sc_docc`) | Builds 13 DocC archives | swift package / docc | Sync | 2 | — |
| GitHub (`x_github`) | ci.sh (`sc_ci`) | Runs on push, PR and tag (macOS 14 + 26) | GitHub Actions | Async | 2 | — |
| SwilChainA2A (`sc_a2a`) | SwilChainHTTP (`sc_http`) | Serves A2A over | Swift import | Sync | 3 | — |
| SwilChainA2A (`sc_a2a`) | SwilChainAgents (`sc_agents`) | Wraps agents as remote tasks | Swift import | Sync | 3 | — |
| SwilChainA2A (`sc_a2a`) | SwilChainCore (`sc_core`) | Depends on | Swift import | Sync | 3 | — |
| SwilChainMCP (`sc_mcp`) | SwilChainTools (`sc_tools`) | Exposes ToolRegistry tools | Swift import | Sync | 3 | — |
| SwilChainMCP (`sc_mcp`) | SwilChainHTTP (`sc_http`) | HTTP transport | Swift import | Sync | 3 | — |
| SwilChainMCP (`sc_mcp`) | SwilChainCore (`sc_core`) | Depends on | Swift import | Sync | 3 | — |
| SwilChainAgents (`sc_agents`) | SwilChainBackends (`sc_backends`) | BackendAgent runs backends | Swift import | Sync | 3 | — |
| SwilChainAgents (`sc_agents`) | SwilChainCore (`sc_core`) | Depends on | Swift import | Sync | 3 | — |
| SwilChainFoundationModels (`sc_fm`) | SwilChainCore (`sc_core`) | Implements LLM | Swift import | Sync | 3 | — |
| SwilChainEmbed (`sc_embed`) | SwilChainCore (`sc_core`) | Implements Embedder | Swift import | Sync | 3 | — |
| SwilChainBackends (`sc_backends`) | SwilChainCore (`sc_core`) | Depends on | Swift import | Sync | 3 | — |
| SwilChainTools (`sc_tools`) | SwilChainCore (`sc_core`) | Implements Tool | Swift import | Sync | 3 | — |
| SwilChainHTTP (`sc_http`) | SwilChainCore (`sc_core`) | Implements LLM (HTTPLLM) | Swift import | Sync | 3 | — |
| SwilChainMemory (`sc_memory`) | SwilChainCore (`sc_core`) | Implements Memory | Swift import | Sync | 3 | — |
| SwilChainRAG (`sc_rag`) | SwilChainStore (`sc_store`) | Stores index in SQLite | Swift import | Sync | 3 | — |
| SwilChainRAG (`sc_rag`) | SwilChainCore (`sc_core`) | Implements Retriever | Swift import | Sync | 3 | — |
| SwilChainTrace (`sc_trace`) | SwilChainStore (`sc_store`) | Writes spans to SQLite | Swift import | Sync | 3 | — |
| SwilChainTrace (`sc_trace`) | SwilChainCore (`sc_core`) | Implements Tracer | Swift import | Sync | 3 | — |
| SwilChainStore (`sc_store`) | SwilChainCore (`sc_core`) | Implements Checkpointer, KeyValueStore | Swift import | Sync | 3 | — |
| SwilChainBackends (`sc_backends`) | Claude Code CLI (`x_claude`) | Spawns claude -p stream-json | Process + CLIStream | Async | 3 | — |
| SwilChainBackends (`sc_backends`) | Codex CLI (`x_codex`) | Spawns codex exec | Process + CLIStream | Async | 3 | — |
| SwilChainBackends (`sc_backends`) | Gemini CLI (`x_gemini`) | Spawns gemini | Process + CLIStream | Async | 3 | — |
| SwilChainFoundationModels (`sc_fm`) | Apple Foundation Models (`x_fm`) | Generates on-device | FoundationModels | Sync | 3 | — |
| SwilChainHTTP (`sc_http`) | Model provider APIs (`x_llmapi`) | HTTPLLM completions [ASSUMPTION] | HTTPS | Sync | 3 | — |
| Tests/Consumer (`sc_consumer`) | SwilChainCore (`sc_core`) | Plain import (all 13 products) | Swift import | Sync | 3 | — |
| Studio App (`st_app`) | Wiring (`wiring`) | Builds framework objects via | Swift call | Sync | 3 | — |
| studio CLI (`st_cli`) | Wiring (`wiring`) | Builds framework objects via | Swift call | Sync | 3 | — |
| studio CLI (`st_cli`) | Scheduler + Quota (`sched`) | run --drain ticks | Swift call | Sync | 3 | — |
| Studio App (`st_app`) | Diagnostics (`diag`) | Diagnostics screen reads | Swift call | Sync | 3 | — |
| Role MCP server (`st_rolemcp`) | MCPServer (`mcpserver`) | Starts role server | Swift call | Sync | 3 | — |
| Scheduler + Quota (`sched`) | Workflow / ProductPipeline (`workflow`) | Starts Workflow.run(workId) on a FairScheduler thread | Swift call | Async | 3 | — |
| Scheduler + Quota (`sched`) | DB (`dbmod`) | Expires/claims leases, reads work rows | Swift call | Sync | 3 | — |
| Workflow / ProductPipeline (`workflow`) | Experts / Models / Adaptive (`experts`) | Runs agent steps via Experts.dispatch | Swift call | Sync | 3 | — |
| Workflow / ProductPipeline (`workflow`) | DB (`dbmod`) | Checkpoints wf, writes steps and spans | Swift call | Sync | 3 | — |
| Workflow / ProductPipeline (`workflow`) | Approvals & Release (`approvals`) | Requests approval, builds manifest, executes release | Swift call | Sync | 3 | — |
| Workflow / ProductPipeline (`workflow`) | Proof & verification (`proof`) | runChecks, Proof.ledger, DeviceRun, Learn | Swift call | Sync | 3 | — |
| Workflow / ProductPipeline (`workflow`) | Board & knowledge (`board`) | Records notes and lessons | Swift call | Sync | 3 | — |
| Workflow / ProductPipeline (`workflow`) | Project ops (`misc`) | Git.commit after build/debug/quick_fix | Swift call | Sync | 3 | — |
| Experts / Models / Adaptive (`experts`) | Providers (`providers`) | Providers.get(p).run(RunSpec) | Swift call | Sync | 3 | — |
| Experts / Models / Adaptive (`experts`) | MCPServer (`mcpserver`) | Selects one role server per run | MCPLaunch config | Sync | 3 | — |
| Experts / Models / Adaptive (`experts`) | Captures (`captures`) | Captures.begin / finish | Swift call | Sync | 3 | — |
| Experts / Models / Adaptive (`experts`) | DB (`dbmod`) | steps, audit, routes, board | Swift call | Sync | 3 | — |
| Experts / Models / Adaptive (`experts`) | Board & knowledge (`board`) | Reads Lessons and Board notes for the prompt | Swift call | Sync | 3 | — |
| MCPServer (`mcpserver`) | AgentTools (`agenttools`) | Registers role tools | Swift call | Sync | 3 | — |
| MCPServer (`mcpserver`) | MCP bridges (`bridges`) | Proxies external MCP tools | Swift call | Sync | 3 | — |
| MCPServer (`mcpserver`) | DB (`dbmod`) | Audits each call (hash chain, redacted args) | Swift call | Sync | 3 | — |
| Owner access (`ownerside`) | MCPServer (`mcpserver`) | Serves owner tools through | Swift call | Sync | 3 | — |
| Owner access (`ownerside`) | DB (`dbmod`) | Inserts work rows (queue_work, A2A task) | Swift call | Sync | 3 | — |
| Diagnostics (`diag`) | DB (`dbmod`) | Reads the same records | Swift call | Sync | 3 | — |
| Diagnostics (`diag`) | Capture artifacts (`st_caps`) | Reads capture artifacts | JSON files | Sync | 3 | — |
| DB (`dbmod`) | studio.db (`st_db`) | Reads/writes | SQLite WAL | Sync | 3 | — |
| DB (`dbmod`) | Studio home (`st_home`) | Locates studio.db under GAME_STUDIO_HOME | filesystem | Sync | 3 | — |
| Captures (`captures`) | Capture artifacts (`st_caps`) | Writes step-M.json, keeps newest 20 | JSON files | Sync | 3 | — |
| Providers (`providers`) | Claude Code CLI (`x_claude`) | Spawns agent CLI child process | Process, stream-json | Async | 3 | — |
| Providers (`providers`) | Codex CLI (`x_codex`) | Spawns agent CLI child process | Process | Async | 3 | — |
| Providers (`providers`) | Gemini CLI (`x_gemini`) | Spawns agent CLI child process | Process | Async | 3 | — |
| MCP bridges (`bridges`) | Xcode toolchain (`x_xcode`) | xcode_* tools via mcpbridge | MCP stdio | Sync | 3 | — |
| MCP bridges (`bridges`) | VS Code + studio-mcp extension (`x_vscode`) | vscode_* tools | MCP | Sync | 3 | — |
| MCP bridges (`bridges`) | github-mcp-server (`x_ghmcp`) | github_* tools | MCP stdio | Sync | 3 | — |
| AgentTools (`agenttools`) | Project workdir (`st_repo`) | Files, commands and builds in the workdir | filesystem, pty in Sandbox | Sync | 3 | — |
| Project ops (`misc`) | Project workdir (`st_repo`) | Commits with Studio-Work trailers; reverts partial edits | git | Sync | 3 | — |
| Project ops (`misc`) | Xcode toolchain (`x_xcode`) | Apple.build / test, simulator | xcodebuild, simctl | Sync | 3 | — |
| Proof & verification (`proof`) | Xcode toolchain (`x_xcode`) | DeviceRun installs and launches | devicectl | Sync | 3 | — |
| Proof & verification (`proof`) | DB (`dbmod`) | Writes evidence rows | Swift call | Sync | 3 | — |
| Approvals & Release (`approvals`) | Owner (`owner`) | Approval request + Notify | Notify | Async | 3 | — |
| Approvals & Release (`approvals`) | App Store Connect (`x_asc`) | Uploads release (not yet live) | ASC API [ASSUMPTION] | Async | 3 | — |
| Approvals & Release (`approvals`) | Steam (`x_steam`) | Uploads release | Steamworks [ASSUMPTION] | Async | 3 | — |
| Approvals & Release (`approvals`) | DB (`dbmod`) | approvals, decisions, audit | Swift call | Sync | 3 | — |
| Board & knowledge (`board`) | DB (`dbmod`) | board, kv, rag index | Swift call | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainA2A (`sc_a2a`) | A2AServer, KVTaskStore | Swift import | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainEmbed (`sc_embed`) | EmbedderLoader | Swift import | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainBackends (`sc_backends`) | StudioBackendHost | Swift import | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainTools (`sc_tools`) | Sandbox, WebTools | Swift import | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainRAG (`sc_rag`) | SQLiteRetriever, FilterChain, WebDocumentLoader | Swift import | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainMemory (`sc_memory`) | Blackboard, KVConversationMemory, RetrieverMemory | Swift import | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainTrace (`sc_trace`) | SQLiteTracer | Swift import | Sync | 3 | — |
| Wiring (`wiring`) | SwilChainStore (`sc_store`) | SQLiteDatabase, SQLiteCheckpointer | Swift import | Sync | 3 | — |
| Workflow / ProductPipeline (`workflow`) | SwilChainAgents (`sc_agents`) | ProductPipeline -> StateGraph | Swift import | Sync | 3 | — |
| Experts / Models / Adaptive (`experts`) | SwilChainAgents (`sc_agents`) | Router.best / route | Swift import | Sync | 3 | — |
| Scheduler + Quota (`sched`) | SwilChainAgents (`sc_agents`) | FairScheduler | Swift import | Sync | 3 | — |
| Providers (`providers`) | SwilChainBackends (`sc_backends`) | Backend typealiases, RetryingBackend | Swift import | Sync | 3 | — |
| MCPServer (`mcpserver`) | SwilChainMCP (`sc_mcp`) | MCPToolServer | Swift import | Sync | 3 | — |
| Owner access (`ownerside`) | SwilChainMCP (`sc_mcp`) | OwnerMCP -> MCPToolServer | Swift import | Sync | 3 | — |
| Owner access (`ownerside`) | SwilChainHTTP (`sc_http`) | Remote -> HTTPServer | Swift import | Sync | 3 | — |
| MCP bridges (`bridges`) | SwilChainMCP (`sc_mcp`) | MCPClient | Swift import | Sync | 3 | — |
| AgentTools (`agenttools`) | SwilChainTools (`sc_tools`) | AgentFiles, AgentTerm (imports SwilChainAgents unused) | Swift import | Sync | 3 | — |
| DB (`dbmod`) | SwilChainStore (`sc_store`) | SQLiteDatabase | Swift import | Sync | 3 | — |
| Captures (`captures`) | SwilChainCore (`sc_core`) | CaptureSession (0.4.0) | Swift import | Sync | 3 | — |
| ToolAgent (`cd_toolagent`) | Agent (`cd_agent`) | implements | — | UML implements | 4 | — |
| ToolAgent (`cd_toolagent`) | LLM (`cd_llm`) | calls model | — | UML uses | 4 | — |
| ToolAgent (`cd_toolagent`) | Tool (`cd_tool`) | dispatches tools | — | UML uses | 4 | — |
| ToolAgent (`cd_toolagent`) | AgentMiddleware (`cd_mw`) | runs hooks | — | UML uses | 4 | — |
| Router (`cd_router`) | Agent (`cd_agent`) | routes between | — | UML depends | 4 | — |
| StateGraph (`cd_graph`) | Checkpointer (`cd_ckpt`) | checkpoints after every step | — | UML uses | 4 | — |
| StateGraph (`cd_graph`) | Tracer (`cd_tracer`) | opens spans | — | UML uses | 4 | — |
| RetryingBackend (`cd_retry`) | AgentBackend (`cd_backend`) | implements and wraps inner | — | UML implements | 4 | — |
| RetryingBackend (`cd_retry`) | BackendHost (`cd_host`) | reads settings | — | UML uses | 4 | — |
| CLI backends (`cd_clib`) | AgentBackend (`cd_backend`) | implements | — | UML implements | 4 | — |
| CLI backends (`cd_clib`) | BackendHost (`cd_host`) | binary, mcpCommand | — | UML uses | 4 | — |
| SQLiteCheckpointer (`cd_sqlckpt`) | Checkpointer (`cd_ckpt`) | implements | — | UML implements | 4 | — |
| SQLiteCheckpointer (`cd_sqlckpt`) | SQLiteDatabase (`cd_sqlite`) | stores in | — | UML uses | 4 | — |
| SQLiteTracer (`cd_sqltracer`) | Tracer (`cd_tracer`) | implements | — | UML implements | 4 | — |
| SQLiteTracer (`cd_sqltracer`) | SQLiteDatabase (`cd_sqlite`) | stores in | — | UML uses | 4 | — |
| ProductPipeline (`cx_pipeline`) | StateGraph (`cd_graph`) | runs on | — | UML uses | 4 | — |
| Experts (`cx_dispatch`) | Router (`cd_router`) | Router.best/route | — | UML uses | 4 | — |
| Experts (`cx_dispatch`) | RetryingBackend (`cd_retry`) | runs RunSpec | — | UML uses | 4 | — |
| Experts (`cx_dispatch`) | Captures (`cx_captures`) | begin/finish | — | UML uses | 4 | — |
| Captures (`cx_captures`) | CaptureSession (`cd_cap`) | wraps | — | UML composes | 4 | — |
| StudioBackendHost (`cx_host`) | BackendHost (`cd_host`) | implements | — | UML implements | 4 | — |
| Studio App (`st_app`) | Owner access (`ownerside`) | Queues work, records approvals | Swift call | Sync | 3 | — |
| studio CLI (`st_cli`) | Owner access (`ownerside`) | approve <code>; serves owner MCP and Remote | Swift call | Sync | 3 | — |
| studio CLI (`st_cli`) | Diagnostics (`diag`) | studio diag | Swift call | Sync | 3 | — |

## Dynamic views

### D1 · Queue and schedule a work item

Scope: StudioCore (`st_core`)

| Step | From | To | Description | Technology |
|---|---|---|---|---|
| 1 | Owner (`owner`) | Studio App (`st_app`) | Queue work (kind, payload: start / plan / capture) | SwiftUI |
| 2 | Studio App (`st_app`) | Owner access (`ownerside`) | Submit work item (same path as OwnerMCP queue_work / A2A task) | Swift call |
| 3 | Owner access (`ownerside`) | DB (`dbmod`) | INSERT work row | Swift call |
| 4 | DB (`dbmod`) | studio.db (`st_db`) | Persist work row | SQLite WAL |
| 5 | Owner (`owner`) | studio CLI (`st_cli`) | studio run --drain [--wait-quota] | Terminal |
| 6 | studio CLI (`st_cli`) | Scheduler + Quota (`sched`) | Scheduler.tick: expire leases (audit lease.expired), Quota.autoRefresh, pick candidates | Swift call |
| 7 | Scheduler + Quota (`sched`) | DB (`dbmod`) | Claim repo lease repo:<project>; renew every lease_ttl_s / 3 | Swift call |
| 8 | Scheduler + Quota (`sched`) | Workflow / ProductPipeline (`workflow`) | FairScheduler thread studio-work-* runs Workflow.run(workId) | Swift call |
| 9 | Workflow / ProductPipeline (`workflow`) | DB (`dbmod`) | checkpointer.load(wf): resume at saved step, else entry(kind); open root span | Swift call |
| 10 | Workflow / ProductPipeline (`workflow`) | Experts / Models / Adaptive (`experts`) | StateGraph.run(thread: workId) dispatches agent nodes | Swift call |
| 11 | Workflow / ProductPipeline (`workflow`) | DB (`dbmod`) | Checkpoint after every step; on end finished / blocked / waitForQuota, release lease | Swift call |

### D2 · Anatomy of one agent step

Scope: StudioCore (`st_core`)

| Step | From | To | Description | Technology |
|---|---|---|---|---|
| 1 | Workflow / ProductPipeline (`workflow`) | Experts / Models / Adaptive (`experts`) | Experts.dispatch(workId, node, kind, title, instructions, schema) | Swift call |
| 2 | Experts / Models / Adaptive (`experts`) | DB (`dbmod`) | Reuse steps row node:attempt if done; checkBudget; route() via Models.choice, Quota, Router (QA avoids builder's provider) | Swift call |
| 3 | Experts / Models / Adaptive (`experts`) | Board & knowledge (`board`) | Prompt context: Lessons (RetrieverMemory over RAG), Board notes, criteria ids, write scope | Swift call |
| 4 | Experts / Models / Adaptive (`experts`) | DB (`dbmod`) | INSERT steps(running), audit agent.start, Spans.open | Swift call |
| 5 | Experts / Models / Adaptive (`experts`) | Captures (`captures`) | Captures.begin (opt-in CaptureSession) | Swift call |
| 6 | Experts / Models / Adaptive (`experts`) | Providers (`providers`) | Providers.get(p).run(RunSpec) through RetryingBackend | Swift call |
| 7 | Providers (`providers`) | Claude Code CLI (`x_claude`) | Spawn claude -p stream-json; save session_id live for resume | child process |
| 8 | Claude Code CLI (`x_claude`) | Role MCP server (`st_rolemcp`) | Launch studio mcp --role <role> --project --work; call tools | MCP JSON-RPC stdio |
| 9 | Role MCP server (`st_rolemcp`) | MCPServer (`mcpserver`) | Start role server; enforce allow-list | Swift call |
| 10 | MCPServer (`mcpserver`) | AgentTools (`agenttools`) | file_* / term_* / rag_search / apple_* with write-scope check | Swift call |
| 11 | AgentTools (`agenttools`) | Project workdir (`st_repo`) | Files, commands, builds in workdir | filesystem, pty |
| 12 | MCPServer (`mcpserver`) | DB (`dbmod`) | Audit each call with redacted args (hash chain) | Swift call |
| 13 | Experts / Models / Adaptive (`experts`) | Captures (`captures`) | Captures.finish -> CaptureArtifact; Spans.tools / retries / close (usage, cost, model) | Swift call |
| 14 | Captures (`captures`) | Capture artifacts (`st_caps`) | Write step-M.json + .meta.json (newest 20) | JSON files |
| 15 | Experts / Models / Adaptive (`experts`) | DB (`dbmod`) | model.validate (strict schema) ok: steps done, Board.record, Adaptive outcome; typed JSON returned to node | Swift call |

### D3 · Failure and retry paths

Scope: StudioCore (`st_core`)

| Step | From | To | Description | Technology |
|---|---|---|---|---|
| 1 | Experts / Models / Adaptive (`experts`) | Providers (`providers`) | run(RunSpec) returns throttled or needs sign-in | Swift call |
| 2 | Experts / Models / Adaptive (`experts`) | DB (`dbmod`) | steps throttled; audit provider.switched | Swift call |
| 3 | Experts / Models / Adaptive (`experts`) | Providers (`providers`) | Retry on next provider, or tier up after a failed strict-schema validation | Swift call |
| 4 | Workflow / ProductPipeline (`workflow`) | DB (`dbmod`) | No provider left: waitForQuota(until) sets not_before; lease released | Swift call |
| 5 | Workflow / ProductPipeline (`workflow`) | Proof & verification (`proof`) | verify: runChecks fails -> route to debug (bounded by debug_rounds) | Swift call |
| 6 | Workflow / ProductPipeline (`workflow`) | Experts / Models / Adaptive (`experts`) | debug step (root cause first), then re-verify | Swift call |
| 7 | Workflow / ProductPipeline (`workflow`) | Project ops (`misc`) | Blocked fix: revert partial edits | Swift call |
| 8 | Workflow / ProductPipeline (`workflow`) | Approvals & Release (`approvals`) | give_up / qa_unresolved: Notify.send | Swift call |
| 9 | Approvals & Release (`approvals`) | Owner (`owner`) | Failure notice | Notify |
| 10 | Scheduler + Quota (`sched`) | DB (`dbmod`) | Scheduler.recordFailure; a restart resumes from checkpoint and reused steps spend nothing | Swift call |

### D4 · Acceptance, owner gate and release

Scope: StudioCore (`st_core`)

| Step | From | To | Description | Technology |
|---|---|---|---|---|
| 1 | Workflow / ProductPipeline (`workflow`) | Proof & verification (`proof`) | acceptance_gate: Proof.ledger per criterion vs candidate sha | Swift call |
| 2 | Proof & verification (`proof`) | Xcode toolchain (`x_xcode`) | DeviceRun on ready iPhone / iPad / this Mac (no agent) | devicectl |
| 3 | Proof & verification (`proof`) | DB (`dbmod`) | evidence (device); failed proof routes to debug | Swift call |
| 4 | Workflow / ProductPipeline (`workflow`) | Approvals & Release (`approvals`) | package: Release.manifest; gate: Approvals.request bound to build + metadata digest | Swift call |
| 5 | Approvals & Release (`approvals`) | Owner (`owner`) | Approval request + Notify | Notify |
| 6 | Owner (`owner`) | Studio App (`st_app`) | Approve in app (or studio approve <code>) | SwiftUI |
| 7 | Studio App (`st_app`) | Owner access (`ownerside`) | Record approval | Swift call |
| 8 | Owner access (`ownerside`) | DB (`dbmod`) | approvals row (digest-checked) | Swift call |
| 9 | Workflow / ProductPipeline (`workflow`) | Approvals & Release (`approvals`) | release: Release.execute (idempotent; dry-run unless approved) | Swift call |
| 10 | Approvals & Release (`approvals`) | App Store Connect (`x_asc`) | Upload (service simulator for soak; live ASC not yet selected) | ASC API [ASSUMPTION] |
| 11 | Approvals & Release (`approvals`) | DB (`dbmod`) | evidence, decisions, approvals, audit | Swift call |

### D5 · Explain a run from recorded evidence

Scope: StudioCore (`st_core`)

| Step | From | To | Description | Technology |
|---|---|---|---|---|
| 1 | Owner (`owner`) | Studio App (`st_app`) | Open Diagnostics for work N | SwiftUI |
| 2 | Studio App (`st_app`) | Diagnostics (`diag`) | Load run | Swift call |
| 3 | Diagnostics (`diag`) | DB (`dbmod`) | Read steps, spans, audit, routes, evidence | Swift call |
| 4 | DB (`dbmod`) | studio.db (`st_db`) | SELECT | SQLite WAL |
| 5 | Diagnostics (`diag`) | Capture artifacts (`st_caps`) | Read CaptureArtifact: events, causal links, retries, cost | JSON files |

### D6 · SwilChain CI verification

Scope: SwilChain (`swilchain`)

| Step | From | To | Description | Technology |
|---|---|---|---|---|
| 1 | GitHub (`x_github`) | ci.sh (`sc_ci`) | Run on push / PR / tag | GitHub Actions |
| 2 | ci.sh (`sc_ci`) | SwilChainTests (`sc_tests`) | swift build --build-tests -warnings-as-errors; swift test | bash, swift |
| 3 | SwilChainTests (`sc_tests`) | SwilChain libraries (`sc_lib`) | Per-module tests + FrameworkRulesTests | swift test |
| 4 | ci.sh (`sc_ci`) | Tests/Consumer (`sc_consumer`) | Build plain-import client | swift build |
| 5 | Tests/Consumer (`sc_consumer`) | SwilChain libraries (`sc_lib`) | Import all 13 products | SwiftPM |
| 6 | ci.sh (`sc_ci`) | DocC archives (`sc_docc`) | Build 13 DocC archives | docc |

## Deployment

### Production · Owner's Mac (local only)

| Node | Inside | Kind | Technology | Count | Runs | Description | Properties |
|---|---|---|---|---|---|---|---|
| Owner's Mac (`mac`) | — | Deployment node | macOS 14+ (Apple silicon [ASSUMPTION]) | 1 | — | Single workstation; no cloud hosting, VPC, load balancer, CDN or DNS. | failover: none; region: local; replicas: 1 |
| Studio.app process (`n_app`) | `mac` | Deployment node | SwiftUI app | 1 | Studio App (`st_app`), StudioCore (`st_core`) | — | — |
| studio CLI processes (`n_cli`) | `mac` | Deployment node | run --drain, serve, owner MCP | 1 | studio CLI (`st_cli`), StudioCore (`st_core`) | — | — |
| Agent CLI child processes (`n_agent`) | `mac` | Deployment node | one per agent step, up to maxParallel | 1 | Claude Code CLI (`x_claude`), Codex CLI (`x_codex`), Gemini CLI (`x_gemini`) | — | — |
| Role MCP server processes (`n_role`) | `mac` | Deployment node | one per agent step | 1 | Role MCP server (`st_rolemcp`), StudioCore (`st_core`) | — | — |
| ~/.game-studio (`n_fs`) | `mac` | Deployment node | APFS | 1 | studio.db (`st_db`), Capture artifacts (`st_caps`), Studio home (`st_home`) | — | — |
| Project workdirs (`n_proj`) | `mac` | Deployment node | APFS + git | 1 | Project workdir (`st_repo`) | — | — |
| Claude Code / Codex config (`n_cc`) | `mac` | Deployment node | ~/.claude, ~/.codex [ASSUMPTION] | 1 | game-studio plugin (`st_plugin`), gs scripts (`st_gs`), Plugin state (`st_gsstate`), Codex sync (`st_instcodex`) | — | — |
| Developer tools (`n_tools`) | `mac` | Deployment node | Xcode.app, VS Code, github-mcp-server | 1 | Xcode toolchain (`x_xcode`), VS Code + studio-mcp extension (`x_vscode`), github-mcp-server (`x_ghmcp`) | — | — |
| CLI credential stores (`n_kc`) | `mac` | Infrastructure node | Keychain / CLI config [ASSUMPTION] | 1 | — | Provider sign-ins owned by each agent CLI; Studio stores no API keys [ASSUMPTION]. | — |
| iPhone / iPad (`n_dev`) | — | Deployment node | iOS / iPadOS | 1 | Test devices (`x_devices`) | — | — |
| Internet SaaS (`n_cloud`) | — | Deployment node | HTTPS | 1 | — | Third-party hosted services. | — |
| Model provider clouds (`n_llm`) | `n_cloud` | Deployment node | Anthropic / OpenAI / Google | 1 | Model provider APIs (`x_llmapi`) | — | — |
| GitHub (`n_gh`) | `n_cloud` | Deployment node | github.com | 1 | GitHub (`x_github`) | — | — |
| Distribution (`n_store`) | `n_cloud` | Deployment node | App Store Connect, Steam | 1 | App Store Connect (`x_asc`), Steam (`x_steam`) | — | — |

| From | To | Description | Technology |
|---|---|---|---|
| `x_claude` | `n_kc` | Reads provider sign-in | Keychain / file [ASSUMPTION] |
| `x_codex` | `n_kc` | Reads provider sign-in | Keychain / file [ASSUMPTION] |

### CI · SwilChain on GitHub Actions

| Node | Inside | Kind | Technology | Count | Runs | Description | Properties |
|---|---|---|---|---|---|---|---|
| GitHub Actions (`gha`) | — | Deployment node | GitHub-hosted macOS runners | 1 | — | — | — |
| macOS runner (`r14`) | `gha` | Deployment node | macOS 14+ [ASSUMPTION: exact image] | 1 | ci.sh (`sc_ci`), SwilChainTests (`sc_tests`), Tests/Consumer (`sc_consumer`), Examples (`sc_examples`), DocC archives (`sc_docc`), SwilChain libraries (`sc_lib`) | — | — |
| macOS 26 runner (`r26`) | `gha` | Deployment node | macOS 26 | 1 | SwilChainTests (`sc_tests`) | FoundationModels tests. | — |
| GitHub Releases (`gh_rel`) | — | Infrastructure node | github.com | 1 | — | Release notes from the CHANGELOG section once tagged CI passes. | — |

| From | To | Description | Technology |
|---|---|---|---|
| `sc_ci` | `gh_rel` | Publishes release after tagged CI passes | GitHub API |

## Assumptions

1. Modelling: SwilChain's 13 library products are components of one 'SwilChain libraries' container, because a library is not separately deployable; at runtime they run inside Studio processes.
2. Modelling: StudioCore is drawn as a container (a Swift library) so its 16 components can be shown once; it is linked into Studio App, studio CLI and the role MCP server process.
3. Owner MCP (game-studio MCP tools) is served by the studio CLI over stdio; the diagram only names OwnerMCP.
4. Remote HTTP / A2A server is hosted by 'studio serve'; the diagram names Remote and A2A but not the hosting process or port.
5. Notify uses macOS user notifications; the diagram only says Notify.send to owner.
6. Agent CLIs call hosted model APIs over HTTPS with their own sign-ins; Studio stores no provider keys.
7. VS Code bridge transport is MCP (stdio or local socket); not stated.
8. App Store Connect and Steam integrations use their public APIs; live ASC upload is not yet selected (diagram o8).
9. gs scripts build/notarize through Xcode tooling and upload to stores; diagram only says 'build, notarize, uploads'.
10. CI runner images are GitHub-hosted macOS 14+ and macOS 26; only 'FM tests (macOS 26)' is drawn.
11. Production is the owner's single Mac; there is no cloud region, VPC, load balancer, CDN, DNS or replica.
12. A 'Framework consumer' person and a 'Remote A2A client' system are added to make implied actors explicit.
13. Code-level members come from the public Swift signatures in SwilChain 0.4.0 sources; Studio-side members (Experts, ProductPipeline, Captures) are abbreviated from the diagram.
14. CaptureLive listens on 127.0.0.1 with a bearer token; the port is a configurable default not shown in the diagram.

## Architecture decisions

| ID | Decision | Status | Date |
|---|---|---|---|
| ADR-01 | [One SwiftPM product per concept; zero-dependency core](#adr-adr-01-one-swiftpm-product-per-concept-zero-dependency-core) | accepted | — |
| ADR-02 | [Framework has no client knowledge; client pins an exact version](#adr-adr-02-framework-has-no-client-knowledge-client-pins-an-exact-version) | accepted | — |
| ADR-03 | [Delegate agent turns to vendor CLIs](#adr-adr-03-delegate-agent-turns-to-vendor-clis) | accepted | — |
| ADR-04 | [Role-scoped MCP server per run; orchestrator owns side effects](#adr-adr-04-role-scoped-mcp-server-per-run-orchestrator-owns-side-effects) | accepted | — |
| ADR-05 | [Checkpointed StateGraph with step reuse](#adr-adr-05-checkpointed-stategraph-with-step-reuse) | accepted | — |
| ADR-06 | [SQLite (WAL) as the single system of record](#adr-adr-06-sqlite-wal-as-the-single-system-of-record) | accepted | — |
| ADR-07 | [Digest-bound owner approval before release](#adr-adr-07-digest-bound-owner-approval-before-release) | accepted | — |
| ADR-08 | [Opt-in, bounded, private capture for diagnostics](#adr-adr-08-opt-in-bounded-private-capture-for-diagnostics) | accepted | — |
| ADR-09 | [Fair scheduling with per-project repo leases](#adr-adr-09-fair-scheduling-with-per-project-repo-leases) | accepted | — |
| ADR-10 | [Independent verification across providers](#adr-adr-10-independent-verification-across-providers) | accepted | — |
| ADR-0001 | [Original Python / LangGraph architecture](#adr-adr-0001-original-python--langgraph-architecture) | superseded | — |

### ADR ADR-01 One SwiftPM product per concept; zero-dependency core

**Context.** Callers should import only what they use and substitute fixtures through the same protocols.

**Decision.** SwilChainCore holds protocols and value types with no dependencies; providers and integrations ship as separate products depending on Core.

**Consequences.** Replaceable parts and small binaries; 13 products to version, document (13 DocC archives) and test.

### ADR ADR-02 Framework has no client knowledge; client pins an exact version

**Context.** Studio is the first client; the framework must stay reusable.

**Decision.** Framework targets never read Studio config/DB; configuration is injected via init. Studio pins SwilChain exact 0.4.0 and reaches internals only via @_spi(Internal).

**Consequences.** Clean boundary enforced by FrameworkRulesTests; upgrades need a deliberate pin bump and contract tests.

### ADR ADR-03 Delegate agent turns to vendor CLIs

**Context.** Claude Code, Codex and Gemini CLIs already implement agent loops, auth and native tools.

**Decision.** SwilChainBackends spawns the CLIs and parses their streams; Studio routes per step between providers.

**Consequences.** No API keys in Studio and access to subscription quotas; coupling to CLI output formats and rate limits (throttling path). ToolAgent stays unused by Studio (two agent loops).

### ADR ADR-04 Role-scoped MCP server per run; orchestrator owns side effects

**Context.** Agents must not commit, release or record evidence on their own.

**Decision.** Each agent step gets one 'studio mcp --role' server with an allow-list and write scope; agents return typed JSON validated against a strict schema; the Workflow performs checks, commits, records and releases.

**Consequences.** Least privilege and auditable tool calls; extra process per step.

### ADR ADR-05 Checkpointed StateGraph with step reuse

**Context.** Long runs are interrupted by quota, crashes and owner pauses.

**Decision.** ProductPipeline runs on SwilChain StateGraph with SQLiteCheckpointer; steps are keyed node:attempt so a restart returns saved results.

**Consequences.** Crash-safe resume without re-spending tokens; unlisted routes stop a run.

### ADR ADR-06 SQLite (WAL) as the single system of record

**Context.** Local single-user product needing durable, queryable state.

**Decision.** studio.db holds work, checkpoints, steps, spans, audit hash chain, evidence, approvals, leases, board and RAG index.

**Consequences.** Simple ops and backups; single-host only; the plugin still keeps a second store (.game/state.json).

### ADR ADR-07 Digest-bound owner approval before release

**Context.** Releases are irreversible and outward-facing.

**Decision.** Approvals.request is bound to the build + metadata digest; Release.execute is idempotent and dry-run unless approved.

**Consequences.** A changed build invalidates approval; release requires the owner in the loop.

### ADR ADR-08 Opt-in, bounded, private capture for diagnostics

**Context.** Developers and tests must see the same causes and costs of a run.

**Decision.** CaptureSession (SwilChain 0.4.0) records events and causal links per step; Studio keeps the newest 20 artifacts per work item.

**Consequences.** Explains retries by recorded dependencies; overlaps with SQLiteTracer spans and Diag/RunDump (loose end 6).

### ADR ADR-09 Fair scheduling with per-project repo leases

**Context.** Several work items compete for providers and the same repo.

**Decision.** FairScheduler groups by project with maxParallel threads; a repo lease repo:<project> is claimed and renewed every lease_ttl_s/3.

**Consequences.** No concurrent writers per repo; expired leases are audited and reclaimed.

### ADR ADR-10 Independent verification across providers

**Context.** Self-review by the same model is weak evidence.

**Decision.** decide uses a second expert on another provider; QA avoids the builder's provider; acceptance needs a proof per criterion (device run or audit).

**Consequences.** Higher confidence at more token cost; depends on at least two signed-in providers.

### ADR ADR-0001 Original Python / LangGraph architecture

**Context.** Studio began in Python (release.py, approvals.py, mcp SDK).

**Decision.** Rewritten in Swift on SwilChain; only decision 1 of ADR-0001 is marked superseded.

**Consequences.** ADR-0001 text is stale (loose end 10).

## Risks and gaps

| Severity | Risk | Description | Recommendation |
|---|---|---|---|
| low | Unused framework surface | Studio never uses AgentBuilder, Guardrail, AgentMiddleware, TypedTool, HTTPLLM, FoundationModels, OSLog/OTel tracers, A2AClient (loose end 4). | Keep them verified by Examples and the consumer check, or mark them experimental in DocC. |
| medium | Two agent loops | Workflow runs on StateGraph but agent turns go through Studio's Experts.dispatch; ToolAgent appears only in a fixture (loose end 5). | Document Experts.dispatch as the supported loop or move it onto BackendAgent/ToolAgent hooks. |
| medium | Three overlapping observability paths | SQLiteTracer spans, SwilChain Capture and Diag/RunDump/Replay each explain runs (loose end 6). | Pick Capture as the causal source of truth and derive the other views from it. |
| medium | Hot-spot files | CLI.swift at the type-checker limit; Workflow 988 loc; Diag 948 loc; StudioApp 7.2k loc in 10 files (loose end 7). | Split the CLI command table and the largest views by feature. |
| medium | Static singletons and env-var state selection | Studio composes through static Wiring/Config and selects state via GAME_STUDIO_HOME; tests switch the env var (loose end 8). | Inject a context object from the entry points; keep the env var only as a default. |
| medium | Two state stores for one product | Plugin .game/state.json (python) vs studio.db (Swift) (loose end 9). | Make the plugin read/write through studio CLI or owner MCP. |
| low | Stale ADR-0001 | ADR-0001 still describes Python/LangGraph-era details; only decision 1 is marked superseded (loose end 10). | Mark all superseded parts and link the Swift ADRs. |
| low | Dead import in AgentTools.swift | Imports SwilChainAgents but uses only SwilChainTools types (loose end 11). | Remove the import. |
| high | No encryption at rest or backup for studio.db and captures | Audit trail, evidence, approvals and redacted tool args live in plain SQLite/JSON under the home folder; a single disk is the only copy [ASSUMPTION: no backup in the diagram]. | Document reliance on FileVault; add scheduled backup (e.g. sqlite .backup) and state RPO/RTO. |
| high | Agent CLIs run with the owner's credentials | Child CLIs inherit provider sign-ins and the user's environment; the role MCP server constrains tools but CLI-native tools may bypass it unless disabled (BackendHost.nativeTools). | Verify native tools are disabled per role and run term_* only inside the Sandbox; add a test that a role cannot reach outside its write scope. |
| medium | Prompt injection via web and repo content | web_*, rag_search and repo files feed untrusted text into agents that hold write tools. | Keep allow-lists narrow for roles that read the web; require owner gate for any outward action (already true for release). |
| medium | Vendor CLI coupling | Stream formats and flags of claude/codex/gemini CLIs can change without notice. | Pin CLI versions in setup and keep CLIStream contract tests with recorded fixtures. |
| low | Live store upload not selected | Release.execute runs a service simulator; App Store Connect live upload is not chosen (o8). | Decide the upload path before the first real release and add a contract test. |
| low | Diagram layout issues in the source | Several source arrows pass through other shapes (e1, e5, e6, e7, e11, e62, eo6, es3b) and the 'plain import' label overlaps a box. | Use the generated C4 frames as the maintained views. |

## Notes

### Step 0 · Input inventory and traceability

Source: `docs/architecture/swilchain-azarga-architecture.excalidraw` (435 elements, 5 zones, ~150 labelled shapes, ~90 arrows, 1 legend). Every source shape maps to a model element, relationship, view step or note below.

| Source zone / IDs | Model location |
|---|---|
| zone0 title (SwilChain package, 13 products) | system `swilchain`, container `sc_lib` |
| a2a, mcp, agents, fm, embed, backends, tools, http, rag, memory, trace, store, core | components `sc_a2a` … `sc_core` (loc in technology) |
| c_llm, c_tool, c_ret, c_store, c_mw, c_build, c_cap | code `cd_llm`, `cd_tool`, `cd_ret`, `cd_ckpt`+`cd_tracer`, `cd_mw`, `cd_build`, `cd_cap` |
| t_tests, t_ex, t_cons, t_ci | containers `sc_tests`, `sc_examples`, `sc_consumer`, `sc_ci` (+ `sc_docc` from the ci label) |
| e0–e14 (Package.swift deps) | component relationships in sc_lib (+ implicit Core deps) |
| e15–e17 | `sc_consumer → sc_lib/sc_core`, `sc_ci → sc_tests/sc_consumer` |
| *_uses texts (blue Studio notes) | relationships `wiring/workflow/experts/sched/providers/mcpserver/ownerside/bridges/agenttools/dbmod/captures → sc_*` |
| v1 (StudioCore imports 12 products, exact 0.4.0) | `st_core → sc_lib`, `studio → swilchain` |
| zone1 title, owner, app, cli, wiring | `studio`, `owner`, `st_app`, `st_cli`, `wiring` |
| sched, workflow, experts, providers, ownerside, agenttools, mcpserver, bridges, db, approvals, proof, board, captures, diag, misc | StudioCore components (db → `dbmod`) |
| e18–e21, e33–e46 | container/component relationships of the same names |
| p_* (pipeline summary), p_entry, research…qa_unres, eg*, e48–e57, v2–v6, entries | note 'Pipeline state machine' |
| zone2 plugin, gs, instcodex, e65, e66 | `st_plugin`, `st_gs` (+ `st_gsstate`), `st_instcodex` |
| x_claude, x_codex, x_gemini, x_xcode, x_vscode, x_gh, x_store, x_home | `x_claude`, `x_codex`, `x_gemini`, `x_xcode` (+ `x_devices`), `x_vscode`, `x_ghmcp` (+ `x_github`), `x_asc` + `x_steam`, `st_home` |
| e58–e64, e46 | providers/bridges/approvals/dbmod external relationships |
| zone3 le, le1–le3 (resolved) | note 'Resolved loose ends' |
| le4–le11 | risks with the same titles |
| legend | note 'Legend mapping' |
| z4 / L1, a1–a6, ea0–ea4 | dynamic view D1 |
| L2 graph | note 'Pipeline state machine' |
| L3 o1–o8, eo5–eo8 | note 'Orchestrator duties' + D3/D4 |
| L4 c1–c8, ec0–ec6, w_cli, w_mcp, t1–t4, ed*, tools_note | dynamic view D2, `st_rolemcp`, `agenttools`, `bridges` |
| w_db, w_caps, w_repo, w_diag, w_owner2, es1–es7, elink | `st_db`, `st_caps`, `st_repo`, `diag`, `owner`, D2/D4/D5 |

**Ambiguities flagged:** arrow v1 and elink end on zones (not shapes); x_home is an ellipse though it is Studio-owned; 'misc' box has no arrows; 'A2A task' and 'Remote' have no drawn caller; Notify, OwnerMCP and Remote transports/ports are unstated; x_store merges two stores; no deployment, auth or backup information is drawn.

### Pipeline state machine (ProductPipeline, 16 nodes)

Yellow = agent step via Experts.dispatch; grey = orchestrator only; red = owner.

```mermaid
stateDiagram-v2
  [*] --> research: product
  [*] --> plan: feature (payload.plan)
  [*] --> build: feature / fix
  [*] --> package: release
  [*] --> qa: qa
  [*] --> quick_fix: small fix
  research --> decide
  decide --> plan
  decide --> [*]: may finish
  plan --> build
  build --> verify
  verify --> qa: pass
  verify --> debug: fail
  debug --> verify: re-check
  debug --> give_up: rounds spent
  qa --> acceptance_gate: pass
  qa --> debug: findings
  qa --> qa_unresolved: unresolved
  qa_unresolved --> package
  qa_unresolved --> [*]
  acceptance_gate --> device: real device
  acceptance_gate --> audit: agent-made proof
  acceptance_gate --> debug: failed proof
  acceptance_gate --> package: proven
  acceptance_gate --> [*]: may finish
  quick_fix --> build: 2nd failed check
  quick_fix --> [*]: may finish
  package --> gate
  gate --> release: approved
  gate --> [*]: may end
  release --> [*]
  give_up --> [*]
```

| Node | Actor | Purpose |
|---|---|---|
| research | agent | topics in parallel |
| decide | agent (2nd expert, other provider) | may finish |
| plan | agent | acceptance criteria |
| build / fix | agent | root cause first |
| verify | orchestrator | runChecks |
| debug | agent | bounded by debug_rounds |
| give_up | orchestrator | rounds spent → Notify, recordFailure |
| qa | agent (not the builder) | independent findings |
| qa_unresolved | owner | Notify → package or finish |
| acceptance_gate | orchestrator | Proof.ledger per criterion |
| device | orchestrator | DeviceRun |
| audit | agent | evidence audit |
| package | agent | listing + manifest |
| gate | owner | approval |
| release | orchestrator | dry-run unless approved |
| quick_fix | agent | one agent, no plan |

payload.start may enter any node; quick_fix → qa only for explicit criteria; give_up and qa_unresolved are also reachable from verify, qa, gate, device and audit.

### Orchestrator duties around agents (lane 3)

Agents only return typed results; every check, commit, record and release call happens in the Workflow.

1. Git.commit after build / debug / quick_fix with trailers Studio-Work, Studio-Node; audit git.commit; blocked fix → revert partial edits.
2. verify: runChecks → Apple.build/test (xcodebuild, simctl) or Checks.run (owner commands) → evidence rows; Lessons.outcome.
3. qa / acceptance_gate: Proof.ledger per criterion vs candidate sha, Verification.qaFindings, Learn.label, Lessons.confirm.
4. give_up / qa_unresolved: Notify.send to owner, Scheduler.recordFailure.
5. device: DeviceRun.run, no agent (ready iPhone/iPad or this Mac) → evidence (device).
6. decide → decisions row; package → Release.manifest.
7. gate: Approvals.request bound to the build + metadata digest; owner answers in the app or `studio approve <code>`.
8. release: Release.execute (service sim for soak; live ASC upload not yet selected).

### Cross-cutting concerns

**Security.** AuthN: local macOS user; agent CLIs use their own provider sign-ins; CaptureLive requires a bearer token on 127.0.0.1; owner approvals are digest-bound codes. AuthZ: per-role tool allow-lists, write-scope checks on file_*, term_* inside the macOS Sandbox, owner gate before release. Trust boundaries: (1) Studio process ↔ agent CLI child (untrusted model output, validated by strict schema); (2) role MCP server ↔ project workdir; (3) Mac ↔ internet SaaS; (4) framework ↔ client (no client knowledge, SPI). Encryption in transit: HTTPS for model APIs, GitHub, stores [ASSUMPTION]; stdio and loopback locally. At rest: none in the app; relies on FileVault [ASSUMPTION]. Secrets: none stored by Studio [ASSUMPTION]; repo rule 'never commit secrets'.

**Observability.** Spans via SQLiteTracer (usage, cost, model per step), audit hash chain for every tool call and lifecycle event (agent.start, lease.expired, provider.switched, git.commit), opt-in CaptureArtifacts with causal links, Diag / RunDump / Replay / Soak, StudioApp Diagnostics; OSLog/OTel tracers exist in SwilChain but are unused.

**Resilience.** RetryingBackend; provider failover and tier-up; waitForQuota with not_before; leases with TTL renewal and expiry; StateGraph checkpoints after every step; step reuse keyed node:attempt; bounded debug_rounds; idempotent Release.execute. No DR: single machine; RPO = last disk backup, RTO = reinstall + restore [ASSUMPTION]; restore points exist (misc: Restore).

**Data flow and PII.** Prompts contain project source, task text, preferences and lessons; they leave the Mac to model providers (confidential source code). studio.db holds audit with redacted args, evidence, approvals (owner identity), routes; captures are opt-in, private by default and redacted (Redactor). No end-customer PII is drawn. Classify: project code = confidential; studio.db/captures = internal-sensitive; plugin state = internal.

**Compliance.** Store submission rules (InfoPlistAudit, App Store / Steam); provider terms of service for CLI use; no regulated data identified.

**CI/CD.** SwilChain: GitHub Actions runs .github/ci.sh (build -warnings-as-errors, swift test, 13 DocC archives, consumer build, FM tests on macOS 26); tag → CI → GitHub release from CHANGELOG. Studio pins the tag exactly and runs contract tests against Tests/Fixtures/v1. Studio releases go through the pipeline's own gate and release nodes.

### Resolved loose ends (from the source, verified 2026-12-01)

1. RESOLVED: Studio pins SwilChain exact 0.4.0 (was 0.2.0 while tags reached 0.3.2).
2. RESOLVED: CaptureSession / CaptureArtifact ship in SwilChain 0.4.0, so the pinned build compiles Captures.swift without SWILCHAIN_PATH.
3. RESOLVED: the WIP landed (swilchain PR #6 + Release 0.4.0; azarga 986ffc3); both trees clean.

### Legend mapping from the source diagram

Source legend: grey arrow = target dependency from Package.swift (every target also depends on SwilChainCore) → component relationships in sc_lib, technology 'Swift import'. Blue = Studio import edge → relationships from StudioCore components to sc_* components. Red dashed = loose end → risks. Green fill = resolved loose end → note above. Numbers = lines of Swift (wc -l) → element technology. Generated views use the standard C4 key on every frame (person, internal system/container/component, external = grey, database shape, dashed group boundary).

## Appendix A · Structurizr DSL

Paste into Structurizr (Lite, cloud or CLI) to render the same model with automatic layout.

```
workspace "SwilChain + azarga Studio — C4 model" "azarga Studio is a local, owner-supervised studio that turns queued work items (product, feature, fix, release, qa, small fix) into verified, owner-approved releases. A scheduler drains work, a checkpointed 16-node StateGraph pipeline (research → decide → plan → build → verify → qa → acceptance_gate → package → gate → release, with bounded debug, quick_fix, device/audit proof and give_up/qa_unresolved exits) orchestrates each item, and every agent step is delegated to a Claude, Codex or Gemini CLI that may only act through a role-scoped MCP server. The orchestrator, not the agents, runs checks, commits, records evidence, requests digest-bound approvals and releases. SwilChain is the Swift framework underneath: 13 library products (core protocols, backends, tools, MCP, A2A, HTTP, RAG, memory, tracing, SQLite store, embeddings, Foundation Models); Studio imports 12 of them pinned at exact 0.4.0. Source: docs/architecture/swilchain-azarga-architecture.excalidraw (verified 2026-12-01: swi…" {
    !identifiers flat
    model {
        owner = person "Owner" "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain." "" {
            properties {
                "owner" "azarga"
            }
        }
        extdev = person "Framework consumer" "[ASSUMPTION] Any Swift developer who imports the public SwilChain package into their own macOS app. Not drawn in the source diagram; implied by the public repo and the plain-import consumer check." "" {
            properties {
                "owner" "Third party"
            }
        }
        studio = softwareSystem "azarga Studio" "Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server." "" {
            properties {
                "technology" "Swift 6, SwiftUI, macOS 14+"
                "owner" "azarga (0123azhar/azarga, studio/app)"
                "pin" "SwilChain exact 0.4.0"
                "size" "StudioCore 16.1k loc / 71 files; StudioApp 7.2k loc / 10 files"
                "verified" "azarga 986ffc3, 2026-12-01"
            }
            group "Studio executables" {
                st_app = container "Studio App" "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files." "SwiftUI macOS app" "" {
                    properties {
                        "auth" "local user session"
                        "runtime" "macOS 14+ process"
                        "scaling" "single instance"
                        "statefulness" "stateless UI; state in studio.db"
                    }
                }
                st_cli = container "studio CLI" "Command surface: run --drain [--wait-quota], approve <code>, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit." "Swift executable (CLI.swift, 692 loc)" "" {
                    properties {
                        "runtime" "macOS process, launched by owner or agent CLI"
                        "statefulness" "stateless; state in studio.db"
                    }
                }
                st_rolemcp = container "Role MCP server" "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args." "studio mcp --role <role> --project --work; MCP JSON-RPC stdio" "" {
                    properties {
                        "auth" "role allow-list + write scope"
                        "interface" "MCP tools: file_*, term_*, web_*, rag_search, repo_*, failure_record, decision_record, release_manifest, apple_build/test/install_launch, project_check, ui_*, xcode_*, github_*, vscode_*"
                        "lifetime" "one per agent step"
                    }
                }
            }
            st_core = container "StudioCore" "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal))." "Swift 6 library (16.1k loc, 71 files)" "" {
                properties {
                    "composition" "static singletons Wiring and Config"
                    "state selector" "GAME_STUDIO_HOME env var"
                }
                group "Composition & scheduling" {
                    wiring = component "Wiring" "Composition root: the only place framework objects meet Config and DB. Builds A2AServer, KVTaskStore, EmbedderLoader, StudioBackendHost, Sandbox, WebTools, SQLiteRetriever, FilterChain, WebDocumentLoader, Blackboard, KVConversationMemory, RetrieverMemory, SQLiteTracer." "Wiring.swift" ""
                    sched = component "Scheduler + Quota" "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:<project> (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings." "Scheduler.swift on SwilChain FairScheduler" ""
                    workflow = component "Workflow / ProductPipeline" "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents." "Workflow.swift (988 loc), ProductPipeline.swift" "" {
                        properties {
                            "code.cx_pipeline" "ProductPipeline [Swift enum/struct]: Declares the 16 nodes, their routes and entry(kind); runs on StateGraph. | members: +routes: [String: Set<String>]  // 16 nodes; +entry(kind) -> node; +run(workId)  // Workflow.run"
                            "code.relationship.172" "cx_pipeline uses cd_graph: runs on"
                        }
                    }
                }
                group "Agent dispatch" {
                    experts = component "Experts / Models / Adaptive" "Experts.dispatch: deterministic router for specialist, provider and tier; builds the prompt; records steps; validates typed output against a strict schema; fails over or tiers up; Experts.control handles owner pause/cancel." "Experts.swift" "" {
                        properties {
                            "code.cx_dispatch" "Experts [Swift]: Per-step agent dispatch (lane 4 of the diagram). | members: +static dispatch(workId, node, kind, title, instructions, model, ...) -> typed JSON; -route() // Models.choice, Quota, Router.best/route; -checkBudget(); +control(workId)  // pause/cancel"
                            "code.relationship.173" "cx_dispatch uses cd_router: Router.best/route"
                            "code.relationship.174" "cx_dispatch uses cd_retry: runs RunSpec"
                            "code.relationship.175" "cx_dispatch uses cx_captures: begin/finish"
                        }
                    }
                    providers = component "Providers" "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends; Providers.get(p).run(RunSpec); Providers.mcpCommand launches the role MCP server." "Providers.swift" "" {
                        properties {
                            "code.cx_host" "StudioBackendHost [Swift]: Studio's BackendHost: binaries, settings, native tools, role MCP launch, cancellation. | members: +binary(backend) -> String; +mcpCommand(role, project, run, actor) -> MCPLaunch; +isCancelled(run) throws -> Bool"
                            "code.relationship.177" "cx_host implements cd_host: implements"
                        }
                    }
                    mcpserver = component "MCPServer" "One role server per run (research / planning / engineer / qa / release); role allow-lists, write-scope checks, audited tool calls." "MCPServer.swift on SwilChain MCPToolServer" ""
                    agenttools = component "AgentTools" "file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools); rag_search, repo_*, record tools; apple_* and ui_* produce evidence." "AgentTools.swift on SwilChainTools" ""
                    bridges = component "MCP bridges" "Proxy xcode_*, vscode_*, github_* tools from external MCP servers into the role server." "XcodeMCP, VSCodeMCP, GitHubMCP (StdioMCP client)" ""
                }
                group "Owner & remote access" {
                    ownerside = component "Owner access" "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server; inserts work rows." "OwnerMCP, StudioAgent, ChatBot, A2A, Remote" ""
                }
                group "Records & evidence" {
                    dbmod = component "DB" "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing." "DB.swift on SQLiteDatabase" ""
                    approvals = component "Approvals & Release" "Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications." "Approvals, Release, Notify, AppStoreConnect" ""
                    proof = component "Proof & verification" "Proof ledger per acceptance criterion vs candidate sha; runChecks (Apple.build/test or owner Checks.run) -> evidence rows; DeviceRun on real devices; Learn classifier + routing labels; QA findings." "Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification" ""
                    board = component "Board & knowledge" "Git-blob-bound notes (Blackboard), RAG index, Lessons (RetrieverMemory over RAG), embeddings." "Board, Rag, Lessons, Embed" ""
                }
                group "Diagnostics" {
                    captures = component "Captures" "Opt-in CaptureSession per step (begin/finish -> CaptureArtifact); CaptureLive serves captures on 127.0.0.1 with a bearer token." "Captures, CaptureFixture, CaptureLive" "" {
                        properties {
                            "code.cx_captures" "Captures [Swift]: Opt-in capture lifecycle per step. | members: +begin(step) -> CaptureSession?; +finish(session) -> CaptureArtifact; newest 20 per work item"
                            "code.relationship.176" "cx_captures composes cd_cap: wraps"
                        }
                    }
                    diag = component "Diagnostics" "Reads the same records (studio.db, captures) to explain runs: studio diag, diagnose_work, run dumps, replay, soak tests." "Diag (948 loc), Diagnose, RunDump, Replay, Soak" ""
                }
                group "Project ops" {
                    misc = component "Project ops" "Project registry, Git.commit with Studio-Work/Studio-Node trailers (revert partial edits on blocked fix), Apple build/test, simulator control, sync, shared memory, setup, restore points." "Projects, Git, Apple, Simulator, Sync, AIMem, Setup, Restore" ""
                }
            }
            group "Studio home (~/.game-studio)" {
                st_db = container "studio.db" "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors)." "SQLite (WAL) via SwilChainStore SQLiteDatabase" "Database" {
                    properties {
                        "data owned" "all Studio run state"
                        "encryption at rest" "none known [ASSUMPTION: relies on FileVault]"
                        "retention" "not stated"
                    }
                }
                st_caps = container "Capture artifacts" "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item." "JSON files: captures/work-N/step-M.json + .meta.json" "Database" {
                    properties {
                        "bounded" "20 per work item"
                        "privacy" "opt-in, redacted"
                    }
                }
                st_home = container "Studio home" "Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it." "Directory ~/.game-studio (GAME_STUDIO_HOME)" "Database" {
                    properties {
                        "selected by" "GAME_STUDIO_HOME"
                    }
                }
            }
            group "Owner projects" {
                st_repo = container "Project workdir" "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope." "git working tree" "Database" {
                    properties {
                        "owner" "Owner"
                    }
                }
            }
            group "game-studio plugin" {
                st_plugin = container "game-studio plugin" "14 skills, 7 gs-* agents, hooks, templates (apple, swift, godot, project) loaded by Claude Code; mirrored to Codex." "Claude Code plugin format (plugins/game-studio)" ""
                st_gs = container "gs scripts" "Plugin helpers: gstate.py state, build, notarize, uploads." "python3 / bash" ""
                st_gsstate = container "Plugin state" "Plugin-side project state, separate from studio.db (loose end 9)." "JSON file .game/state.json" "Database"
                st_instcodex = container "Codex sync" "Keeps Claude Code and Codex in sync: installs the plugin's skills/agents and shared memory into Codex." "install_codex.py + studio aimem" ""
            }
        }
        swilchain = softwareSystem "SwilChain" "Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies; Studio is its first client." "" {
            url "https://github.com/0123azhar/swilchain-public"
            properties {
                "technology" "Swift 6, SwiftPM, macOS 14+"
                "owner" "SwilChain maintainers (0123azhar)"
                "products" "13 library products"
                "version" "0.4.0 (tag = 38ce7cf)"
            }
            sc_lib = container "SwilChain libraries" "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore; providers and integrations are separate products." "13 SwiftPM library products, Swift 6" "" {
                properties {
                    "deployable" "no; linked into the client binary"
                    "deps" "none third-party; SwilChainStore links system sqlite3"
                }
                group "Foundation" {
                    sc_core = component "SwilChainCore" "Protocols and value types, zero dependencies: LLM, Tool, Retriever, Memory, KeyValueStore, Tracer, Checkpointer, middleware, guardrails, AgentBuilder DSL, Capture." "Swift (4818 loc, 20 files)" "" {
                        properties {
                            "code.cd_llm" "LLM [Swift protocol]: Model abstraction; with Message, CompletionRequest/Event, Usage, StopReason. | members: +id: String; +complete(CompletionRequest) async throws -> Completion; +stream(CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error>"
                            "code.cd_tool" "Tool [Swift protocol]: Tool abstraction; TypedTool derives schemas from typed args; ToolDispatch, ToolRetryPolicy, RetryableToolError. | members: +name: String; +inputSchema: JSONSchema; +hints: ToolHints; +call(JSON) async throws -> String"
                            "code.cd_ret" "Retriever / Memory [Swift protocols]: Retriever, Embedder, DocumentIndex, Memory, ChatSession. | members: +search(RetrievalQuery) async throws -> [Document]; +embed(text, query) async -> [Float]?; +remember(MemoryItem) async throws -> String; +recall(query, scope, k, maxChars) async throws -> [MemoryItem]"
                            "code.cd_ckpt" "Checkpointer [Swift protocol]: Persists StateGraph checkpoints per thread. | members: +load(thread) async throws -> Checkpoint?; +save(thread, Checkpoint) async throws"
                            "code.cd_tracer" "Tracer [Swift protocol]: Span API; with KeyValueStore and Auditor storage protocols. | members: +openSpan(kind, name, attrs, parent, started) async -> Int; +closeSpan(id, SpanEnd) async; Auditor.record(event, actor, scope, run, ref, data); KeyValueStore.get/set(key)"
                            "code.cd_mw" "AgentMiddleware [Swift protocol]: Explicit hooks; with Hooks, Guardrail, RetryPolicy, ErrorRecovery. | members: +beforeLLM / afterLLM; +beforeTool / afterTool; +onError(error, attempt, ctx) -> ErrorRecovery; +onToolFailure(failure, ctx) -> ToolRetryDecision; Guardrail.check(check, ctx) -> GuardrailVerdict"
                            "code.cd_build" "AgentBuilder DSL [Swift result builder]: Declarative assembly; with MockLLM, Redactor, JSON, OutputModel. | members: @resultBuilder AgentBuilder; MockLLM (scripted model); Redactor; OutputModel (typed output)"
                            "code.cd_cap" "CaptureSession [Swift final class (0.4.0)]: Opt-in, bounded, private capture; produces CaptureArtifact with events, causal links (CaptureLink/CaptureWhy), retries, cost; CaptureExpectations for tests. | members: CaptureLimits / CapturePrivacy; CaptureEvent(id), CaptureLink, CaptureWhy; -> CaptureArtifact (Codable); CaptureExpectations"
                        }
                    }
                    sc_store = component "SwilChainStore" "SQLiteDatabase and SQLiteCheckpointer." "Swift (271 loc), system sqlite3" "" {
                        properties {
                            "code.cd_sqlite" "SQLiteDatabase [Swift class over sqlite3]: WAL database used for studio.db. | members: +exec / query(sql, params)"
                            "code.cd_sqlckpt" "SQLiteCheckpointer [Swift]: Checkpointer stored in SQLite (wf table). | members: +load(thread); +save(thread, checkpoint)"
                            "code.relationship.168" "cd_sqlckpt implements cd_ckpt: implements"
                            "code.relationship.169" "cd_sqlckpt uses cd_sqlite: stores in"
                        }
                    }
                }
                group "Runtime" {
                    sc_trace = component "SwilChainTrace" "SQLiteTracer, OSLogTracer, OpenTelemetryTracer." "Swift (397 loc)" "" {
                        properties {
                            "code.cd_sqltracer" "SQLiteTracer [Swift]: Tracer writing spans to SQLite. | members: +openSpan(...); +closeSpan(...)"
                            "code.relationship.170" "cd_sqltracer implements cd_tracer: implements"
                            "code.relationship.171" "cd_sqltracer uses cd_sqlite: stores in"
                        }
                    }
                    sc_tools = component "SwilChainTools" "ToolRegistry, Sandbox (macOS sandbox), AgentFiles, AgentTerm (pty), WebTools." "Swift (1211 loc)" ""
                    sc_agents = component "SwilChainAgents" "ToolAgent, BackendAgent, StateGraph, Router, SubAgent, FairScheduler, TurnCapture." "Swift (1451 loc)" "" {
                        properties {
                            "code.cd_agent" "Agent [Swift protocol]: Agent contract. | members: +name: String; +respond(AgentInput) async throws -> AgentOutput; +stream(AgentInput) -> AsyncThrowingStream<AgentEvent, Error>"
                            "code.cd_toolagent" "ToolAgent [Swift actor]: LLM + tool loop agent (Studio uses it only in a fixture). | members: +respond(AgentInput); +stream(AgentInput)"
                            "code.cd_graph" "StateGraph [Swift final class]: Checkpointed node graph; an unlisted route stops the run. | members: +init(nodes, asyncNodes, routes); +start(thread, initial) -> Checkpoint; +run(thread, from, attrs) -> JSON; +resume(thread, initial, attrs) -> JSON"
                            "code.cd_router" "Router [Swift enum + RouterAgent actor]: Scores and picks a candidate (chosen, scores, skipped). | members: +best(...) / route(...); RouteVerdict; RouterAgent(name, agents, judge)"
                            "code.cd_fair" "FairScheduler [Swift actor]: Fair parallel job runner with per-group fairness. | members: +init(maxParallel, threadPrefix, stackSize); +pick(n, from: [Job], claim) -> [Job]; +start(Job, body); +reap() -> Int"
                            "code.relationship.157" "cd_toolagent implements cd_agent: implements"
                            "code.relationship.158" "cd_toolagent uses cd_llm: calls model"
                            "code.relationship.159" "cd_toolagent uses cd_tool: dispatches tools"
                            "code.relationship.160" "cd_toolagent uses cd_mw: runs hooks"
                            "code.relationship.161" "cd_router depends cd_agent: routes between"
                            "code.relationship.162" "cd_graph uses cd_ckpt: checkpoints after every step"
                            "code.relationship.163" "cd_graph uses cd_tracer: opens spans"
                        }
                    }
                    sc_rag = component "SwilChainRAG" "SQLiteRetriever (FTS5 + vector fusion), filters, chunkers, WebDocumentLoader." "Swift (628 loc), SQLite FTS5" ""
                    sc_memory = component "SwilChainMemory" "Blackboard, KVConversationMemory, RetrieverMemory." "Swift (439 loc)" ""
                }
                group "Providers" {
                    sc_backends = component "SwilChainBackends" "ClaudeCode / Codex / Gemini / Sim backends, RetryingBackend, BackendHost, CLIStream (child-process stream parsing)." "Swift (1028 loc)" "" {
                        properties {
                            "code.cd_backend" "AgentBackend [Swift protocol]: Runs one agent turn through an external CLI. | members: +name: String; +run(RunSpec, onSession) async throws -> RunResult"
                            "code.cd_host" "BackendHost [Swift protocol]: Client-injected configuration for backends. | members: +binary(backend) -> String; +settings(backend) -> BackendSettings; +nativeTools(RunSpec) -> Set<String>; +mcpCommand(role, project, run, actor) -> MCPLaunch; +extraMCPServers() -> [JSON]; +isCancelled(run) throws -> Bool"
                            "code.cd_retry" "RetryingBackend [Swift struct]: Wraps an inner backend with retry policy. | members: +init(inner: SyncAgentBackend, host: BackendHost); +run(RunSpec, onSession) async throws -> RunResult"
                            "code.cd_clib" "CLI backends [ClaudeCodeBackend, CodexBackend, GeminiBackend]: Spawn the CLI and parse its stream via CLIStream. | members: +run(RunSpec, onSession) -> RunResult"
                            "code.relationship.164" "cd_retry implements cd_backend: implements and wraps inner"
                            "code.relationship.165" "cd_retry uses cd_host: reads settings"
                            "code.relationship.166" "cd_clib implements cd_backend: implements"
                            "code.relationship.167" "cd_clib uses cd_host: binary, mcpCommand"
                        }
                    }
                    sc_embed = component "SwilChainEmbed" "CoreMLEmbedder, EmbedderLoader." "Swift (142 loc), CoreML" ""
                    sc_fm = component "SwilChainFoundationModels" "FoundationModelsLLM. Not used by Studio." "Swift (228 loc), macOS 26 only" ""
                }
                group "Integrations" {
                    sc_http = component "SwilChainHTTP" "HTTPServer, HTTPLLM, CompletionFrames." "Swift (545 loc)" ""
                    sc_mcp = component "SwilChainMCP" "MCPServer, MCPClient, MCPToolServer." "Swift (605 loc), JSON-RPC over stdio/HTTP" ""
                    sc_a2a = component "SwilChainA2A" "A2AServer, A2AClient, RemoteAgent, KVTaskStore (bounded retention)." "Swift (792 loc)" ""
                }
            }
            group "Verification" {
                sc_examples = container "Examples" "7 runnable examples: Chat, Declarative, RAG, MCP, A2A, ToolAgent, BuildLogDiagnostics." "SwiftPM executable target" ""
                sc_tests = container "SwilChainTests" "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph)." "SwiftPM test target" ""
                sc_consumer = container "Tests/Consumer" "Plain-import smoke client of all 13 products; proves the public API works without @testable or SPI." "Separate SwiftPM package" ""
                sc_ci = container "ci.sh" "build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26." "bash (.github/ci.sh)" ""
                sc_docc = container "DocC archives" "[ASSUMPTION] 13 documentation archives, one per product, built by CI; publication target not drawn." "DocC" ""
            }
        }
        x_claude = softwareSystem "Claude Code CLI" "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions." "External" {
            properties {
                "technology" "claude -p --output-format stream-json"
                "owner" "Anthropic"
            }
        }
        x_codex = softwareSystem "Codex CLI" "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py." "External" {
            properties {
                "technology" "codex exec / app-server"
                "owner" "OpenAI"
            }
        }
        x_gemini = softwareSystem "Gemini CLI" "Google's agent CLI, third provider for agent steps." "External" {
            properties {
                "technology" "gemini CLI"
                "owner" "Google"
            }
        }
        x_llmapi = softwareSystem "Model provider APIs" "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram." "External" {
            properties {
                "technology" "HTTPS"
                "owner" "Anthropic / OpenAI / Google"
            }
        }
        x_fm = softwareSystem "Apple Foundation Models" "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it." "External" {
            properties {
                "technology" "FoundationModels framework, macOS 26"
                "owner" "Apple"
            }
        }
        x_xcode = softwareSystem "Xcode toolchain" "Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools." "External" {
            properties {
                "technology" "xcodebuild, simctl, devicectl, Xcode mcpbridge"
                "owner" "Apple"
            }
        }
        x_devices = softwareSystem "Test devices" "Real devices used by DeviceRun for acceptance proof (no agent involved)." "External" {
            properties {
                "technology" "iPhone / iPad / this Mac"
                "owner" "Owner"
            }
        }
        x_vscode = softwareSystem "VS Code + studio-mcp extension" "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP." "External" {
            properties {
                "technology" "VS Code, studio-mcp .vsix"
                "owner" "Microsoft (editor); azarga (extension)"
            }
        }
        x_ghmcp = softwareSystem "github-mcp-server" "GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases)." "External" {
            properties {
                "technology" "MCP stdio server"
                "owner" "GitHub"
            }
        }
        x_github = softwareSystem "GitHub" "Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags." "External" {
            properties {
                "technology" "github.com, REST API, Actions"
                "owner" "GitHub"
            }
        }
        x_asc = softwareSystem "App Store Connect" "Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak." "External" {
            properties {
                "technology" "Apple ASC API [ASSUMPTION]"
                "owner" "Apple"
            }
        }
        x_steam = softwareSystem "Steam" "Release target for desktop games (drawn with App Store Connect)." "External" {
            properties {
                "technology" "Steamworks [ASSUMPTION]"
                "owner" "Valve"
            }
        }
        x_a2a = softwareSystem "Remote A2A client" "[ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn." "External" {
            properties {
                "technology" "A2A JSON-RPC over HTTP"
                "owner" "Unknown"
            }
        }
        owner -> studio "Queues work, approves releases, inspects runs" "SwiftUI app / studio CLI / owner MCP" "Sync"
        studio -> owner "Sends approval requests and failure notices" "Notify (macOS notification [ASSUMPTION])" "Async"
        owner -> x_claude "Works with the game-studio plugin and owner tools" "Claude Code session" "Sync"
        extdev -> swilchain "Imports library products" "SwiftPM" "Sync"
        studio -> swilchain "Built on 12 of 13 products, pinned exact 0.4.0" "SwiftPM" "Sync"
        studio -> x_claude "Spawns agent turns" "child process, stream-json stdout" "Async"
        studio -> x_codex "Spawns agent turns; installs skills" "child process (exec / app-server)" "Async"
        studio -> x_gemini "Spawns agent turns" "child process" "Async"
        x_claude -> studio "Calls role-scoped tools" "MCP JSON-RPC over stdio" "Sync"
        x_codex -> studio "Calls role-scoped tools" "MCP JSON-RPC over stdio" "Sync"
        x_gemini -> studio "Calls role-scoped tools" "MCP JSON-RPC over stdio" "Sync"
        x_claude -> x_llmapi "Requests model completions" "HTTPS [ASSUMPTION]" "Sync"
        x_codex -> x_llmapi "Requests model completions" "HTTPS [ASSUMPTION]" "Sync"
        x_gemini -> x_llmapi "Requests model completions" "HTTPS [ASSUMPTION]" "Sync"
        studio -> x_xcode "Builds, tests, installs; proxies xcode_* tools" "xcodebuild/simctl/devicectl; MCP stdio" "Sync"
        x_xcode -> x_devices "Installs and launches builds" "devicectl / USB or network" "Sync"
        studio -> x_vscode "Proxies vscode_* tools" "MCP [ASSUMPTION: stdio]" "Sync"
        studio -> x_ghmcp "Proxies github_* tools" "MCP JSON-RPC stdio" "Sync"
        x_ghmcp -> x_github "Calls GitHub API" "HTTPS REST/GraphQL" "Sync"
        studio -> x_asc "Uploads approved releases (live upload not yet selected)" "ASC API [ASSUMPTION]" "Async"
        studio -> x_steam "Uploads approved releases" "Steamworks [ASSUMPTION]" "Async"
        x_a2a -> studio "Submits tasks that become work rows" "A2A JSON-RPC over HTTP" "Async"
        x_github -> swilchain "Runs CI and publishes tagged releases" "GitHub Actions, macOS runners" "Async"
        swilchain -> x_fm "Generates on-device completions" "FoundationModels (macOS 26)" "Sync"
        owner -> st_app "Queues work, approves, reads diagnostics" "SwiftUI" "Sync"
        owner -> st_cli "Runs run --drain, approve <code>, diag" "Terminal" "Sync"
        x_claude -> st_cli "Calls owner tools (game-studio MCP) [ASSUMPTION: served by studio CLI]" "MCP JSON-RPC stdio" "Sync"
        x_a2a -> st_cli "Submits A2A tasks [ASSUMPTION: studio serve hosts Remote]" "A2A JSON-RPC over HTTP" "Async"
        st_app -> st_core "Calls in-process" "Swift" "Sync"
        st_cli -> st_core "Calls in-process" "Swift" "Sync"
        st_rolemcp -> st_core "Hosts role MCPServer from" "Swift" "Sync"
        st_core -> sc_lib "Imports 12 products (@_exported, @_spi(Internal)), exact 0.4.0" "SwiftPM" "Sync"
        st_core -> st_db "Reads/writes work, wf, steps, spans, audit, evidence, approvals, leases" "SQLite WAL" "Sync"
        st_core -> st_caps "Writes and reads capture artifacts" "JSON files" "Sync"
        st_core -> st_home "Reads config and locates state" "filesystem, GAME_STUDIO_HOME" "Sync"
        st_core -> st_repo "Creates work branches, commits with trailers" "git" "Sync"
        st_core -> x_claude "Spawns agent turn" "child process, stream-json" "Async"
        st_core -> x_codex "Spawns agent turn" "child process" "Async"
        st_core -> x_gemini "Spawns agent turn" "child process" "Async"
        x_claude -> st_rolemcp "Launches (Providers.mcpCommand) and calls role tools" "MCP JSON-RPC stdio" "Sync"
        x_codex -> st_rolemcp "Launches and calls role tools" "MCP JSON-RPC stdio" "Sync"
        x_gemini -> st_rolemcp "Launches and calls role tools" "MCP JSON-RPC stdio" "Sync"
        st_rolemcp -> st_repo "Writes files, runs commands and builds in write scope" "filesystem, pty" "Sync"
        st_rolemcp -> st_db "Audits tool calls; rag_search; records" "SQLite WAL" "Sync"
        st_rolemcp -> x_xcode "apple_build/test/install_launch; xcode_* via mcpbridge" "xcodebuild/simctl/devicectl; MCP stdio" "Sync"
        st_rolemcp -> x_vscode "vscode_* tools" "MCP" "Sync"
        st_rolemcp -> x_ghmcp "github_* tools" "MCP stdio" "Sync"
        st_core -> x_xcode "Runs checks and DeviceRun" "xcodebuild, simctl, devicectl" "Sync"
        st_core -> x_asc "Release.execute (dry-run unless approved)" "ASC API [ASSUMPTION]" "Async"
        st_core -> x_steam "Release.execute" "Steamworks [ASSUMPTION]" "Async"
        st_core -> owner "Approval request + Notify" "Notify" "Async"
        x_claude -> st_plugin "Loads skills, agents, hooks" "Claude Code plugin" "Sync"
        st_plugin -> st_gs "Runs helper scripts" "python3 / bash" "Sync"
        st_gs -> st_gsstate "Reads/writes plugin state" "JSON file" "Sync"
        st_gs -> x_xcode "Builds and notarizes" "xcodebuild/notarytool [ASSUMPTION]" "Sync"
        st_instcodex -> x_codex "Installs plugin skills/agents and shared memory" "python3, file copy" "Sync"
        sc_lib -> x_claude "Spawns CLI and parses stream (backends)" "Process + CLIStream" "Async"
        sc_lib -> x_codex "Spawns CLI (backends)" "Process + CLIStream" "Async"
        sc_lib -> x_gemini "Spawns CLI (backends)" "Process + CLIStream" "Async"
        sc_lib -> x_fm "On-device completions (FoundationModelsLLM)" "FoundationModels" "Sync"
        sc_lib -> x_llmapi "HTTPLLM completions [ASSUMPTION]" "HTTPS" "Sync"
        sc_examples -> sc_lib "Imports products" "Swift import" "Sync"
        sc_tests -> sc_lib "Tests every target; FrameworkRulesTests" "swift test" "Sync"
        sc_tests -> sc_examples "Runs examples as tests" "SwiftPM dependency" "Sync"
        sc_consumer -> sc_lib "Plain import (all 13)" "SwiftPM path dependency" "Sync"
        sc_ci -> sc_tests "build -warnings-as-errors, swift test" "bash, swift" "Sync"
        sc_ci -> sc_consumer "Builds plain-import client" "swift build" "Sync"
        sc_ci -> sc_docc "Builds 13 DocC archives" "swift package / docc" "Sync"
        x_github -> sc_ci "Runs on push, PR and tag (macOS 14 + 26)" "GitHub Actions" "Async"
        sc_a2a -> sc_http "Serves A2A over" "Swift import" "Sync"
        sc_a2a -> sc_agents "Wraps agents as remote tasks" "Swift import" "Sync"
        sc_a2a -> sc_core "Depends on" "Swift import" "Sync"
        sc_mcp -> sc_tools "Exposes ToolRegistry tools" "Swift import" "Sync"
        sc_mcp -> sc_http "HTTP transport" "Swift import" "Sync"
        sc_mcp -> sc_core "Depends on" "Swift import" "Sync"
        sc_agents -> sc_backends "BackendAgent runs backends" "Swift import" "Sync"
        sc_agents -> sc_core "Depends on" "Swift import" "Sync"
        sc_fm -> sc_core "Implements LLM" "Swift import" "Sync"
        sc_embed -> sc_core "Implements Embedder" "Swift import" "Sync"
        sc_backends -> sc_core "Depends on" "Swift import" "Sync"
        sc_tools -> sc_core "Implements Tool" "Swift import" "Sync"
        sc_http -> sc_core "Implements LLM (HTTPLLM)" "Swift import" "Sync"
        sc_memory -> sc_core "Implements Memory" "Swift import" "Sync"
        sc_rag -> sc_store "Stores index in SQLite" "Swift import" "Sync"
        sc_rag -> sc_core "Implements Retriever" "Swift import" "Sync"
        sc_trace -> sc_store "Writes spans to SQLite" "Swift import" "Sync"
        sc_trace -> sc_core "Implements Tracer" "Swift import" "Sync"
        sc_store -> sc_core "Implements Checkpointer, KeyValueStore" "Swift import" "Sync"
        sc_backends -> x_claude "Spawns claude -p stream-json" "Process + CLIStream" "Async"
        sc_backends -> x_codex "Spawns codex exec" "Process + CLIStream" "Async"
        sc_backends -> x_gemini "Spawns gemini" "Process + CLIStream" "Async"
        sc_fm -> x_fm "Generates on-device" "FoundationModels" "Sync"
        sc_http -> x_llmapi "HTTPLLM completions [ASSUMPTION]" "HTTPS" "Sync"
        sc_consumer -> sc_core "Plain import (all 13 products)" "Swift import" "Sync"
        st_app -> wiring "Builds framework objects via" "Swift call" "Sync"
        st_cli -> wiring "Builds framework objects via" "Swift call" "Sync"
        st_cli -> sched "run --drain ticks" "Swift call" "Sync"
        st_app -> diag "Diagnostics screen reads" "Swift call" "Sync"
        st_rolemcp -> mcpserver "Starts role server" "Swift call" "Sync"
        sched -> workflow "Starts Workflow.run(workId) on a FairScheduler thread" "Swift call" "Async"
        sched -> dbmod "Expires/claims leases, reads work rows" "Swift call" "Sync"
        workflow -> experts "Runs agent steps via Experts.dispatch" "Swift call" "Sync"
        workflow -> dbmod "Checkpoints wf, writes steps and spans" "Swift call" "Sync"
        workflow -> approvals "Requests approval, builds manifest, executes release" "Swift call" "Sync"
        workflow -> proof "runChecks, Proof.ledger, DeviceRun, Learn" "Swift call" "Sync"
        workflow -> board "Records notes and lessons" "Swift call" "Sync"
        workflow -> misc "Git.commit after build/debug/quick_fix" "Swift call" "Sync"
        experts -> providers "Providers.get(p).run(RunSpec)" "Swift call" "Sync"
        experts -> mcpserver "Selects one role server per run" "MCPLaunch config" "Sync"
        experts -> captures "Captures.begin / finish" "Swift call" "Sync"
        experts -> dbmod "steps, audit, routes, board" "Swift call" "Sync"
        experts -> board "Reads Lessons and Board notes for the prompt" "Swift call" "Sync"
        mcpserver -> agenttools "Registers role tools" "Swift call" "Sync"
        mcpserver -> bridges "Proxies external MCP tools" "Swift call" "Sync"
        mcpserver -> dbmod "Audits each call (hash chain, redacted args)" "Swift call" "Sync"
        ownerside -> mcpserver "Serves owner tools through" "Swift call" "Sync"
        ownerside -> dbmod "Inserts work rows (queue_work, A2A task)" "Swift call" "Sync"
        diag -> dbmod "Reads the same records" "Swift call" "Sync"
        diag -> st_caps "Reads capture artifacts" "JSON files" "Sync"
        dbmod -> st_db "Reads/writes" "SQLite WAL" "Sync"
        dbmod -> st_home "Locates studio.db under GAME_STUDIO_HOME" "filesystem" "Sync"
        captures -> st_caps "Writes step-M.json, keeps newest 20" "JSON files" "Sync"
        providers -> x_claude "Spawns agent CLI child process" "Process, stream-json" "Async"
        providers -> x_codex "Spawns agent CLI child process" "Process" "Async"
        providers -> x_gemini "Spawns agent CLI child process" "Process" "Async"
        bridges -> x_xcode "xcode_* tools via mcpbridge" "MCP stdio" "Sync"
        bridges -> x_vscode "vscode_* tools" "MCP" "Sync"
        bridges -> x_ghmcp "github_* tools" "MCP stdio" "Sync"
        agenttools -> st_repo "Files, commands and builds in the workdir" "filesystem, pty in Sandbox" "Sync"
        misc -> st_repo "Commits with Studio-Work trailers; reverts partial edits" "git" "Sync"
        misc -> x_xcode "Apple.build / test, simulator" "xcodebuild, simctl" "Sync"
        proof -> x_xcode "DeviceRun installs and launches" "devicectl" "Sync"
        proof -> dbmod "Writes evidence rows" "Swift call" "Sync"
        approvals -> owner "Approval request + Notify" "Notify" "Async"
        approvals -> x_asc "Uploads release (not yet live)" "ASC API [ASSUMPTION]" "Async"
        approvals -> x_steam "Uploads release" "Steamworks [ASSUMPTION]" "Async"
        approvals -> dbmod "approvals, decisions, audit" "Swift call" "Sync"
        board -> dbmod "board, kv, rag index" "Swift call" "Sync"
        wiring -> sc_a2a "A2AServer, KVTaskStore" "Swift import" "Sync"
        wiring -> sc_embed "EmbedderLoader" "Swift import" "Sync"
        wiring -> sc_backends "StudioBackendHost" "Swift import" "Sync"
        wiring -> sc_tools "Sandbox, WebTools" "Swift import" "Sync"
        wiring -> sc_rag "SQLiteRetriever, FilterChain, WebDocumentLoader" "Swift import" "Sync"
        wiring -> sc_memory "Blackboard, KVConversationMemory, RetrieverMemory" "Swift import" "Sync"
        wiring -> sc_trace "SQLiteTracer" "Swift import" "Sync"
        wiring -> sc_store "SQLiteDatabase, SQLiteCheckpointer" "Swift import" "Sync"
        workflow -> sc_agents "ProductPipeline -> StateGraph" "Swift import" "Sync"
        experts -> sc_agents "Router.best / route" "Swift import" "Sync"
        sched -> sc_agents "FairScheduler" "Swift import" "Sync"
        providers -> sc_backends "Backend typealiases, RetryingBackend" "Swift import" "Sync"
        mcpserver -> sc_mcp "MCPToolServer" "Swift import" "Sync"
        ownerside -> sc_mcp "OwnerMCP -> MCPToolServer" "Swift import" "Sync"
        ownerside -> sc_http "Remote -> HTTPServer" "Swift import" "Sync"
        bridges -> sc_mcp "MCPClient" "Swift import" "Sync"
        agenttools -> sc_tools "AgentFiles, AgentTerm (imports SwilChainAgents unused)" "Swift import" "Sync"
        dbmod -> sc_store "SQLiteDatabase" "Swift import" "Sync"
        captures -> sc_core "CaptureSession (0.4.0)" "Swift import" "Sync"
        st_app -> ownerside "Queues work, records approvals" "Swift call" "Sync"
        st_cli -> ownerside "approve <code>; serves owner MCP and Remote" "Swift call" "Sync"
        st_cli -> diag "studio diag" "Swift call" "Sync"
        deploymentEnvironment "Production · Owner's Mac (local only)" {
            dep_prod_mac = deploymentNode "Owner's Mac" "Single workstation; no cloud hosting, VPC, load balancer, CDN or DNS." "macOS 14+ (Apple silicon [ASSUMPTION])" {
                properties {
                    "failover" "none"
                    "region" "local"
                    "replicas" "1"
                }
                dep_prod_n_app = deploymentNode "Studio.app process" "" "SwiftUI app" {
                    dep_prod_n_app_st_app = containerInstance st_app
                    dep_prod_n_app_st_core = containerInstance st_core
                }
                dep_prod_n_cli = deploymentNode "studio CLI processes" "" "run --drain, serve, owner MCP" {
                    dep_prod_n_cli_st_cli = containerInstance st_cli
                    dep_prod_n_cli_st_core = containerInstance st_core
                }
                dep_prod_n_agent = deploymentNode "Agent CLI child processes" "" "one per agent step, up to maxParallel" {
                    dep_prod_n_agent_x_claude = softwareSystemInstance x_claude
                    dep_prod_n_agent_x_codex = softwareSystemInstance x_codex
                    dep_prod_n_agent_x_gemini = softwareSystemInstance x_gemini
                }
                dep_prod_n_role = deploymentNode "Role MCP server processes" "" "one per agent step" {
                    dep_prod_n_role_st_rolemcp = containerInstance st_rolemcp
                    dep_prod_n_role_st_core = containerInstance st_core
                }
                dep_prod_n_fs = deploymentNode "~/.game-studio" "" "APFS" {
                    dep_prod_n_fs_st_db = containerInstance st_db
                    dep_prod_n_fs_st_caps = containerInstance st_caps
                    dep_prod_n_fs_st_home = containerInstance st_home
                }
                dep_prod_n_proj = deploymentNode "Project workdirs" "" "APFS + git" {
                    dep_prod_n_proj_st_repo = containerInstance st_repo
                }
                dep_prod_n_cc = deploymentNode "Claude Code / Codex config" "" "~/.claude, ~/.codex [ASSUMPTION]" {
                    dep_prod_n_cc_st_plugin = containerInstance st_plugin
                    dep_prod_n_cc_st_gs = containerInstance st_gs
                    dep_prod_n_cc_st_gsstate = containerInstance st_gsstate
                    dep_prod_n_cc_st_instcodex = containerInstance st_instcodex
                }
                dep_prod_n_tools = deploymentNode "Developer tools" "" "Xcode.app, VS Code, github-mcp-server" {
                    dep_prod_n_tools_x_xcode = softwareSystemInstance x_xcode
                    dep_prod_n_tools_x_vscode = softwareSystemInstance x_vscode
                    dep_prod_n_tools_x_ghmcp = softwareSystemInstance x_ghmcp
                }
                dep_prod_n_kc = infrastructureNode "CLI credential stores" "Provider sign-ins owned by each agent CLI; Studio stores no API keys [ASSUMPTION]." "Keychain / CLI config [ASSUMPTION]"
            }
            dep_prod_n_dev = deploymentNode "iPhone / iPad" "" "iOS / iPadOS" {
                dep_prod_n_dev_x_devices = softwareSystemInstance x_devices
            }
            dep_prod_n_cloud = deploymentNode "Internet SaaS" "Third-party hosted services." "HTTPS" {
                dep_prod_n_llm = deploymentNode "Model provider clouds" "" "Anthropic / OpenAI / Google" {
                    dep_prod_n_llm_x_llmapi = softwareSystemInstance x_llmapi
                }
                dep_prod_n_gh = deploymentNode "GitHub" "" "github.com" {
                    dep_prod_n_gh_x_github = softwareSystemInstance x_github
                }
                dep_prod_n_store = deploymentNode "Distribution" "" "App Store Connect, Steam" {
                    dep_prod_n_store_x_asc = softwareSystemInstance x_asc
                    dep_prod_n_store_x_steam = softwareSystemInstance x_steam
                }
            }
            dep_prod_n_agent_x_claude -> dep_prod_n_kc "Reads provider sign-in" "Keychain / file [ASSUMPTION]" "Sync"
            dep_prod_n_agent_x_codex -> dep_prod_n_kc "Reads provider sign-in" "Keychain / file [ASSUMPTION]" "Sync"
        }
        deploymentEnvironment "CI · SwilChain on GitHub Actions" {
            dep_ci_gha = deploymentNode "GitHub Actions" "" "GitHub-hosted macOS runners" {
                dep_ci_r14 = deploymentNode "macOS runner" "" "macOS 14+ [ASSUMPTION: exact image]" {
                    dep_ci_r14_sc_ci = containerInstance sc_ci
                    dep_ci_r14_sc_tests = containerInstance sc_tests
                    dep_ci_r14_sc_consumer = containerInstance sc_consumer
                    dep_ci_r14_sc_examples = containerInstance sc_examples
                    dep_ci_r14_sc_docc = containerInstance sc_docc
                    dep_ci_r14_sc_lib = containerInstance sc_lib
                }
                dep_ci_r26 = deploymentNode "macOS 26 runner" "FoundationModels tests." "macOS 26" {
                    dep_ci_r26_sc_tests = containerInstance sc_tests
                }
            }
            dep_ci_gh_rel = infrastructureNode "GitHub Releases" "Release notes from the CHANGELOG section once tagged CI passes." "github.com"
            dep_ci_r14_sc_ci -> dep_ci_gh_rel "Publishes release after tagged CI passes" "GitHub API" "Async"
        }
    }
    views {
        systemContext studio "c4_context_studio" "1 · System context · azarga Studio" {
            include *
            include x_llmapi
            include x_devices
            include x_github
            autoLayout lr
        }
        container studio "c4_container_studio" "2 · Containers · azarga Studio" {
            include *
            autoLayout lr
        }
        component st_core "c4_component_st_core" "3 · Components · StudioCore" {
            include *
            autoLayout lr
        }
        // 4 · Code · Workflow / ProductPipeline: Structurizr has no code views; see the code.* properties of component workflow
        // 4 · Code · Experts / Models / Adaptive: Structurizr has no code views; see the code.* properties of component experts
        // 4 · Code · Providers: Structurizr has no code views; see the code.* properties of component providers
        // 4 · Code · Captures: Structurizr has no code views; see the code.* properties of component captures
        systemContext swilchain "c4_context_swilchain" "1 · System context · SwilChain" {
            include *
            include x_ghmcp
            autoLayout lr
        }
        container swilchain "c4_container_swilchain" "2 · Containers · SwilChain" {
            include *
            autoLayout lr
        }
        component sc_lib "c4_component_sc_lib" "3 · Components · SwilChain libraries" {
            include *
            autoLayout lr
        }
        // 4 · Code · SwilChainCore: Structurizr has no code views; see the code.* properties of component sc_core
        // 4 · Code · SwilChainStore: Structurizr has no code views; see the code.* properties of component sc_store
        // 4 · Code · SwilChainTrace: Structurizr has no code views; see the code.* properties of component sc_trace
        // 4 · Code · SwilChainBackends: Structurizr has no code views; see the code.* properties of component sc_backends
        // 4 · Code · SwilChainAgents: Structurizr has no code views; see the code.* properties of component sc_agents
        systemLandscape "c4_landscape" "0 · System landscape" {
            include *
            autoLayout lr
        }
        dynamic st_core "c4_dynamic_dv_queue" "5 · Dynamic · D1 · Queue and schedule a work item" {
            owner -> st_app "Queue work (kind, payload: start / plan / capture)" "SwiftUI"
            st_app -> ownerside "Submit work item (same path as OwnerMCP queue_work / A2A task)" "Swift call"
            ownerside -> dbmod "INSERT work row" "Swift call"
            dbmod -> st_db "Persist work row" "SQLite WAL"
            owner -> st_cli "studio run --drain [--wait-quota]" "Terminal"
            st_cli -> sched "Scheduler.tick: expire leases (audit lease.expired), Quota.autoRefresh, pick candidates" "Swift call"
            sched -> dbmod "Claim repo lease repo:<project>; renew every lease_ttl_s / 3" "Swift call"
            sched -> workflow "FairScheduler thread studio-work-* runs Workflow.run(workId)" "Swift call"
            workflow -> dbmod "checkpointer.load(wf): resume at saved step, else entry(kind); open root span" "Swift call"
            workflow -> experts "StateGraph.run(thread: workId) dispatches agent nodes" "Swift call"
            workflow -> dbmod "Checkpoint after every step; on end finished / blocked / waitForQuota, release lease" "Swift call"
            autoLayout lr
        }
        dynamic st_core "c4_dynamic_dv_step" "5 · Dynamic · D2 · Anatomy of one agent step" {
            workflow -> experts "Experts.dispatch(workId, node, kind, title, instructions, schema)" "Swift call"
            experts -> dbmod "Reuse steps row node:attempt if done; checkBudget; route() via Models.choice, Quota, Router (QA avoids builder's provider)" "Swift call"
            experts -> board "Prompt context: Lessons (RetrieverMemory over RAG), Board notes, criteria ids, write scope" "Swift call"
            experts -> dbmod "INSERT steps(running), audit agent.start, Spans.open" "Swift call"
            experts -> captures "Captures.begin (opt-in CaptureSession)" "Swift call"
            experts -> providers "Providers.get(p).run(RunSpec) through RetryingBackend" "Swift call"
            providers -> x_claude "Spawn claude -p stream-json; save session_id live for resume" "child process"
            x_claude -> st_rolemcp "Launch studio mcp --role <role> --project --work; call tools" "MCP JSON-RPC stdio"
            st_rolemcp -> mcpserver "Start role server; enforce allow-list" "Swift call"
            mcpserver -> agenttools "file_* / term_* / rag_search / apple_* with write-scope check" "Swift call"
            agenttools -> st_repo "Files, commands, builds in workdir" "filesystem, pty"
            mcpserver -> dbmod "Audit each call with redacted args (hash chain)" "Swift call"
            experts -> captures "Captures.finish -> CaptureArtifact; Spans.tools / retries / close (usage, cost, model)" "Swift call"
            captures -> st_caps "Write step-M.json + .meta.json (newest 20)" "JSON files"
            experts -> dbmod "model.validate (strict schema) ok: steps done, Board.record, Adaptive outcome; typed JSON returned to node" "Swift call"
            autoLayout lr
        }
        dynamic st_core "c4_dynamic_dv_retry" "5 · Dynamic · D3 · Failure and retry paths" {
            experts -> providers "run(RunSpec) returns throttled or needs sign-in" "Swift call"
            experts -> dbmod "steps throttled; audit provider.switched" "Swift call"
            experts -> providers "Retry on next provider, or tier up after a failed strict-schema validation" "Swift call"
            workflow -> dbmod "No provider left: waitForQuota(until) sets not_before; lease released" "Swift call"
            workflow -> proof "verify: runChecks fails -> route to debug (bounded by debug_rounds)" "Swift call"
            workflow -> experts "debug step (root cause first), then re-verify" "Swift call"
            workflow -> misc "Blocked fix: revert partial edits" "Swift call"
            workflow -> approvals "give_up / qa_unresolved: Notify.send" "Swift call"
            approvals -> owner "Failure notice" "Notify"
            sched -> dbmod "Scheduler.recordFailure; a restart resumes from checkpoint and reused steps spend nothing" "Swift call"
            autoLayout lr
        }
        dynamic st_core "c4_dynamic_dv_release" "5 · Dynamic · D4 · Acceptance, owner gate and release" {
            workflow -> proof "acceptance_gate: Proof.ledger per criterion vs candidate sha" "Swift call"
            proof -> x_xcode "DeviceRun on ready iPhone / iPad / this Mac (no agent)" "devicectl"
            proof -> dbmod "evidence (device); failed proof routes to debug" "Swift call"
            workflow -> approvals "package: Release.manifest; gate: Approvals.request bound to build + metadata digest" "Swift call"
            approvals -> owner "Approval request + Notify" "Notify"
            owner -> st_app "Approve in app (or studio approve <code>)" "SwiftUI"
            st_app -> ownerside "Record approval" "Swift call"
            ownerside -> dbmod "approvals row (digest-checked)" "Swift call"
            workflow -> approvals "release: Release.execute (idempotent; dry-run unless approved)" "Swift call"
            approvals -> x_asc "Upload (service simulator for soak; live ASC not yet selected)" "ASC API [ASSUMPTION]"
            approvals -> dbmod "evidence, decisions, approvals, audit" "Swift call"
            autoLayout lr
        }
        dynamic st_core "c4_dynamic_dv_diag" "5 · Dynamic · D5 · Explain a run from recorded evidence" {
            owner -> st_app "Open Diagnostics for work N" "SwiftUI"
            st_app -> diag "Load run" "Swift call"
            diag -> dbmod "Read steps, spans, audit, routes, evidence" "Swift call"
            dbmod -> st_db "SELECT" "SQLite WAL"
            diag -> st_caps "Read CaptureArtifact: events, causal links, retries, cost" "JSON files"
            autoLayout lr
        }
        dynamic swilchain "c4_dynamic_dv_ci" "5 · Dynamic · D6 · SwilChain CI verification" {
            x_github -> sc_ci "Run on push / PR / tag" "GitHub Actions"
            sc_ci -> sc_tests "swift build --build-tests -warnings-as-errors; swift test" "bash, swift"
            sc_tests -> sc_lib "Per-module tests + FrameworkRulesTests" "swift test"
            sc_ci -> sc_consumer "Build plain-import client" "swift build"
            sc_consumer -> sc_lib "Import all 13 products" "SwiftPM"
            sc_ci -> sc_docc "Build 13 DocC archives" "docc"
            autoLayout lr
        }
        deployment * "Production · Owner's Mac (local only)" "c4_deployment_dep_prod" "6 · Deployment · Production · Owner's Mac (local only)" {
            include *
            autoLayout lr
        }
        deployment * "CI · SwilChain on GitHub Actions" "c4_deployment_dep_ci" "6 · Deployment · CI · SwilChain on GitHub Actions" {
            include *
            autoLayout lr
        }
        styles {
            element "Person" {
                shape Person
                background #08427b
                color #ffffff
            }
            element "Software System" {
                background #1168bd
                color #ffffff
            }
            element "Container" {
                background #438dd5
                color #ffffff
            }
            element "Component" {
                background #85bbf0
                color #000000
            }
            element "External" {
                background #999999
                color #ffffff
            }
            element "Database" {
                shape Cylinder
            }
            relationship "Async" {
                dashed true
            }
            relationship "Sync" {
                dashed false
            }
            relationship "Dynamic" {
                dashed true
            }
        }
    }
}
```

## Appendix B · C4-PlantUML

### 1 · System context · azarga Studio

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Component.puml
LAYOUT_LEFT_RIGHT()
title 1 · System context · azarga Studio
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
System(studio, "azarga Studio", "Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
System_Ext(swilchain, "SwilChain", "Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies; Studio is its first client.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases).")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak.")
System_Ext(x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
System_Ext(x_a2a, "Remote A2A client", "[ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.", $tags="indirect")
System_Ext(x_devices, "Test devices", "Real devices used by DeviceRun for acceptance proof (no agent involved).", $tags="indirect")
System_Ext(x_github, "GitHub", "Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.", $tags="indirect")
Rel(owner, studio, "Queues work, approves releases, inspects runs", "SwiftUI app / studio CLI / owner MCP")
Rel(studio, owner, "Sends approval requests and failure notices", "Notify (macOS notification [ASSUMPTION])", $tags="async")
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(studio, swilchain, "Built on 12 of 13 products, pinned exact 0.4.0", "SwiftPM")
Rel(studio, x_claude, "Spawns agent turns", "child process, stream-json stdout", $tags="async")
Rel(studio, x_codex, "Spawns agent turns; installs skills", "child process (exec / app-server)", $tags="async")
Rel(studio, x_gemini, "Spawns agent turns", "child process", $tags="async")
Rel(x_claude, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_codex, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_gemini, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_claude, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_codex, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_gemini, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(studio, x_xcode, "Builds, tests, installs; proxies xcode_* tools", "xcodebuild/simctl/devicectl; MCP stdio")
Rel(x_xcode, x_devices, "Installs and launches builds", "devicectl / USB or network")
Rel(studio, x_vscode, "Proxies vscode_* tools", "MCP [ASSUMPTION: stdio]")
Rel(studio, x_ghmcp, "Proxies github_* tools", "MCP JSON-RPC stdio")
Rel(x_ghmcp, x_github, "Calls GitHub API", "HTTPS REST/GraphQL")
Rel(studio, x_asc, "Uploads approved releases (live upload not yet selected)", "ASC API [ASSUMPTION]", $tags="async")
Rel(studio, x_steam, "Uploads approved releases", "Steamworks [ASSUMPTION]", $tags="async")
Rel(x_a2a, studio, "Submits tasks that become work rows", "A2A JSON-RPC over HTTP", $tags="async")
Rel(x_github, swilchain, "Runs CI and publishes tagged releases", "GitHub Actions, macOS runners", $tags="async")
SHOW_LEGEND()
@enduml
```

### 2 · Containers · azarga Studio

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Component.puml
LAYOUT_LEFT_RIGHT()
title 2 · Containers · azarga Studio
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_a2a, "Remote A2A client", "[ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn.")
Container_Ext(sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore; providers and integrations are separate products.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases).")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak.")
System_Ext(x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
System_Boundary(boundary, "azarga Studio") {
  Container(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
  Container(st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve &#60;code&#62;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
  Container(st_rolemcp, "Role MCP server", "studio mcp --role &#60;role&#62; --project --work; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
  Container(st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  ContainerDb(st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
  ContainerDb(st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
  ContainerDb(st_home, "Studio home", "Directory ~/.game-studio (GAME_STUDIO_HOME)", "Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it.")
  ContainerDb(st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
  Container(st_plugin, "game-studio plugin", "Claude Code plugin format (plugins/game-studio)", "14 skills, 7 gs-* agents, hooks, templates (apple, swift, godot, project) loaded by Claude Code; mirrored to Codex.")
  Container(st_gs, "gs scripts", "python3 / bash", "Plugin helpers: gstate.py state, build, notarize, uploads.")
  ContainerDb(st_gsstate, "Plugin state", "JSON file .game/state.json", "Plugin-side project state, separate from studio.db (loose end 9).")
  Container(st_instcodex, "Codex sync", "install_codex.py + studio aimem", "Keeps Claude Code and Codex in sync: installs the plugin's skills/agents and shared memory into Codex.")
}
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(owner, st_app, "Queues work, approves, reads diagnostics", "SwiftUI")
Rel(owner, st_cli, "Runs run --drain, approve &#60;code&#62;, diag", "Terminal")
Rel(x_claude, st_cli, "Calls owner tools (game-studio MCP) [ASSUMPTION: served by studio CLI]", "MCP JSON-RPC stdio")
Rel(x_a2a, st_cli, "Submits A2A tasks [ASSUMPTION: studio serve hosts Remote]", "A2A JSON-RPC over HTTP", $tags="async")
Rel(st_app, st_core, "Calls in-process", "Swift")
Rel(st_cli, st_core, "Calls in-process", "Swift")
Rel(st_rolemcp, st_core, "Hosts role MCPServer from", "Swift")
Rel(st_core, sc_lib, "Imports 12 products (@_exported, @_spi(Internal)), exact 0.4.0", "SwiftPM")
Rel(st_core, st_db, "Reads/writes work, wf, steps, spans, audit, evidence, approvals, leases", "SQLite WAL")
Rel(st_core, st_caps, "Writes and reads capture artifacts", "JSON files")
Rel(st_core, st_home, "Reads config and locates state", "filesystem, GAME_STUDIO_HOME")
Rel(st_core, st_repo, "Creates work branches, commits with trailers", "git")
Rel(st_core, x_claude, "Spawns agent turn", "child process, stream-json", $tags="async")
Rel(st_core, x_codex, "Spawns agent turn", "child process", $tags="async")
Rel(st_core, x_gemini, "Spawns agent turn", "child process", $tags="async")
Rel(x_claude, st_rolemcp, "Launches (Providers.mcpCommand) and calls role tools", "MCP JSON-RPC stdio")
Rel(x_codex, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(x_gemini, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(st_rolemcp, st_repo, "Writes files, runs commands and builds in write scope", "filesystem, pty")
Rel(st_rolemcp, st_db, "Audits tool calls; rag_search; records", "SQLite WAL")
Rel(st_rolemcp, x_xcode, "apple_build/test/install_launch; xcode_* via mcpbridge", "xcodebuild/simctl/devicectl; MCP stdio")
Rel(st_rolemcp, x_vscode, "vscode_* tools", "MCP")
Rel(st_rolemcp, x_ghmcp, "github_* tools", "MCP stdio")
Rel(st_core, x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(st_core, x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION]", $tags="async")
Rel(st_core, x_steam, "Release.execute", "Steamworks [ASSUMPTION]", $tags="async")
Rel(st_core, owner, "Approval request + Notify", "Notify", $tags="async")
Rel(x_claude, st_plugin, "Loads skills, agents, hooks", "Claude Code plugin")
Rel(st_plugin, st_gs, "Runs helper scripts", "python3 / bash")
Rel(st_gs, st_gsstate, "Reads/writes plugin state", "JSON file")
Rel(st_gs, x_xcode, "Builds and notarizes", "xcodebuild/notarytool [ASSUMPTION]")
Rel(st_instcodex, x_codex, "Installs plugin skills/agents and shared memory", "python3, file copy")
Rel(sc_lib, x_claude, "Spawns CLI and parses stream (backends)", "Process + CLIStream", $tags="async")
Rel(sc_lib, x_codex, "Spawns CLI (backends)", "Process + CLIStream", $tags="async")
Rel(sc_lib, x_gemini, "Spawns CLI (backends)", "Process + CLIStream", $tags="async")
SHOW_LEGEND()
@enduml
```

### 3 · Components · StudioCore

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Component.puml
LAYOUT_LEFT_RIGHT()
title 3 · Components · StudioCore
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Container_Ext(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
Container_Ext(st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve &#60;code&#62;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
Container_Ext(st_rolemcp, "Role MCP server", "studio mcp --role &#60;role&#62; --project --work; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
ContainerDb_Ext(st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
ContainerDb_Ext(st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
ContainerDb_Ext(st_home, "Studio home", "Directory ~/.game-studio (GAME_STUDIO_HOME)", "Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases).")
ContainerDb_Ext(st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak.")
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
  Component(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:&#60;project&#62; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
  Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents.")
  Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier; builds the prompt; records steps; validates typed output against a strict schema; fails over or tiers up; Experts.control handles owner pause/cancel.")
  Component(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends; Providers.get(p).run(RunSpec); Providers.mcpCommand launches the role MCP server.")
  Component(mcpserver, "MCPServer", "MCPServer.swift on SwilChain MCPToolServer", "One role server per run (research / planning / engineer / qa / release); role allow-lists, write-scope checks, audited tool calls.")
  Component(agenttools, "AgentTools", "AgentTools.swift on SwilChainTools", "file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools); rag_search, repo_*, record tools; apple_* and ui_* produce evidence.")
  Component(bridges, "MCP bridges", "XcodeMCP, VSCodeMCP, GitHubMCP (StdioMCP client)", "Proxy xcode_*, vscode_*, github_* tools from external MCP servers into the role server.")
  Component(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server; inserts work rows.")
  Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
  Component(approvals, "Approvals & Release", "Approvals, Release, Notify, AppStoreConnect", "Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications.")
  Component(proof, "Proof & verification", "Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification", "Proof ledger per acceptance criterion vs candidate sha; runChecks (Apple.build/test or owner Checks.run) -&#62; evidence rows; DeviceRun on real devices; Learn classifier + routing labels; QA findings.")
  Component(board, "Board & knowledge", "Board, Rag, Lessons, Embed", "Git-blob-bound notes (Blackboard), RAG index, Lessons (RetrieverMemory over RAG), embeddings.")
  Component(captures, "Captures", "Captures, CaptureFixture, CaptureLive", "Opt-in CaptureSession per step (begin/finish -&#62; CaptureArtifact); CaptureLive serves captures on 127.0.0.1 with a bearer token.")
  Component(diag, "Diagnostics", "Diag (948 loc), Diagnose, RunDump, Replay, Soak", "Reads the same records (studio.db, captures) to explain runs: studio diag, diagnose_work, run dumps, replay, soak tests.")
  Component(misc, "Project ops", "Projects, Git, Apple, Simulator, Sync, AIMem, Setup, Restore", "Project registry, Git.commit with Studio-Work/Studio-Node trailers (revert partial edits on blocked fix), Apple build/test, simulator control, sync, shared memory, setup, restore points.")
}
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(owner, st_app, "Queues work, approves, reads diagnostics", "SwiftUI")
Rel(owner, st_cli, "Runs run --drain, approve &#60;code&#62;, diag", "Terminal")
Rel(x_claude, st_cli, "Calls owner tools (game-studio MCP) [ASSUMPTION: served by studio CLI]", "MCP JSON-RPC stdio")
Rel(x_claude, st_rolemcp, "Launches (Providers.mcpCommand) and calls role tools", "MCP JSON-RPC stdio")
Rel(x_codex, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(x_gemini, st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(st_rolemcp, st_repo, "Writes files, runs commands and builds in write scope", "filesystem, pty")
Rel(st_rolemcp, st_db, "Audits tool calls; rag_search; records", "SQLite WAL")
Rel(st_rolemcp, x_xcode, "apple_build/test/install_launch; xcode_* via mcpbridge", "xcodebuild/simctl/devicectl; MCP stdio")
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
Rel(sc_backends, x_claude, "Spawns claude -p stream-json", "Process + CLIStream", $tags="async")
Rel(sc_backends, x_codex, "Spawns codex exec", "Process + CLIStream", $tags="async")
Rel(sc_backends, x_gemini, "Spawns gemini", "Process + CLIStream", $tags="async")
Rel(st_app, wiring, "Builds framework objects via", "Swift call")
Rel(st_cli, wiring, "Builds framework objects via", "Swift call")
Rel(st_cli, sched, "run --drain ticks", "Swift call")
Rel(st_app, diag, "Diagnostics screen reads", "Swift call")
Rel(st_rolemcp, mcpserver, "Starts role server", "Swift call")
Rel(sched, workflow, "Starts Workflow.run(workId) on a FairScheduler thread", "Swift call", $tags="async")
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
Rel(providers, x_claude, "Spawns agent CLI child process", "Process, stream-json", $tags="async")
Rel(providers, x_codex, "Spawns agent CLI child process", "Process", $tags="async")
Rel(providers, x_gemini, "Spawns agent CLI child process", "Process", $tags="async")
Rel(bridges, x_xcode, "xcode_* tools via mcpbridge", "MCP stdio")
Rel(bridges, x_vscode, "vscode_* tools", "MCP")
Rel(bridges, x_ghmcp, "github_* tools", "MCP stdio")
Rel(agenttools, st_repo, "Files, commands and builds in the workdir", "filesystem, pty in Sandbox")
Rel(misc, st_repo, "Commits with Studio-Work trailers; reverts partial edits", "git")
Rel(misc, x_xcode, "Apple.build / test, simulator", "xcodebuild, simctl")
Rel(proof, x_xcode, "DeviceRun installs and launches", "devicectl")
Rel(proof, dbmod, "Writes evidence rows", "Swift call")
Rel(approvals, owner, "Approval request + Notify", "Notify", $tags="async")
Rel(approvals, x_asc, "Uploads release (not yet live)", "ASC API [ASSUMPTION]", $tags="async")
Rel(approvals, x_steam, "Uploads release", "Steamworks [ASSUMPTION]", $tags="async")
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
Rel(workflow, sc_agents, "ProductPipeline -&#62; StateGraph", "Swift import")
Rel(experts, sc_agents, "Router.best / route", "Swift import")
Rel(sched, sc_agents, "FairScheduler", "Swift import")
Rel(providers, sc_backends, "Backend typealiases, RetryingBackend", "Swift import")
Rel(mcpserver, sc_mcp, "MCPToolServer", "Swift import")
Rel(ownerside, sc_mcp, "OwnerMCP -&#62; MCPToolServer", "Swift import")
Rel(ownerside, sc_http, "Remote -&#62; HTTPServer", "Swift import")
Rel(bridges, sc_mcp, "MCPClient", "Swift import")
Rel(agenttools, sc_tools, "AgentFiles, AgentTerm (imports SwilChainAgents unused)", "Swift import")
Rel(dbmod, sc_store, "SQLiteDatabase", "Swift import")
Rel(captures, sc_core, "CaptureSession (0.4.0)", "Swift import")
Rel(st_app, ownerside, "Queues work, records approvals", "Swift call")
Rel(st_cli, ownerside, "approve &#60;code&#62;; serves owner MCP and Remote", "Swift call")
Rel(st_cli, diag, "studio diag", "Swift call")
SHOW_LEGEND()
@enduml
```

### 4 · Code · Workflow / ProductPipeline

```plantuml
@startuml
title 4 · Code · Workflow / ProductPipeline
skinparam classAttributeIconSize 0
class "ProductPipeline" as cx_pipeline <<Swift enum/struct>> {
  +routes: [String: Set<String>]  // 16 nodes
  +entry(kind) -> node
  +run(workId)  // Workflow.run
}
class "StateGraph" as cd_graph <<Swift final class>> {
  +init(nodes, asyncNodes, routes)
  +start(thread, initial) -> Checkpoint
  +run(thread, from, attrs) -> JSON
  +resume(thread, initial, attrs) -> JSON
}
cx_pipeline --> cd_graph : runs on
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 4 · Code · Experts / Models / Adaptive

```plantuml
@startuml
title 4 · Code · Experts / Models / Adaptive
skinparam classAttributeIconSize 0
class "Experts" as cx_dispatch <<Swift>> {
  +static dispatch(workId, node, kind, title, instructions, model, ...) -> typed JSON
  -route() // Models.choice, Quota, Router.best/route
  -checkBudget()
  +control(workId)  // pause/cancel
}
class "Router" as cd_router <<Swift enum + RouterAgent actor>> {
  +best(...) / route(...)
  RouteVerdict
  RouterAgent(name, agents, judge)
}
class "RetryingBackend" as cd_retry <<Swift struct>> {
  +init(inner: SyncAgentBackend, host: BackendHost)
  +run(RunSpec, onSession) async throws -> RunResult
}
class "Captures" as cx_captures <<Swift>> {
  +begin(step) -> CaptureSession?
  +finish(session) -> CaptureArtifact
  newest 20 per work item
}
cx_dispatch --> cd_router : Router.best/route
cx_dispatch --> cd_retry : runs RunSpec
cx_dispatch --> cx_captures : begin/finish
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 4 · Code · Providers

```plantuml
@startuml
title 4 · Code · Providers
skinparam classAttributeIconSize 0
class "StudioBackendHost" as cx_host <<Swift>> {
  +binary(backend) -> String
  +mcpCommand(role, project, run, actor) -> MCPLaunch
  +isCancelled(run) throws -> Bool
}
class "BackendHost" as cd_host <<Swift protocol>> {
  +binary(backend) -> String
  +settings(backend) -> BackendSettings
  +nativeTools(RunSpec) -> Set<String>
  +mcpCommand(role, project, run, actor) -> MCPLaunch
  +extraMCPServers() -> [JSON]
  +isCancelled(run) throws -> Bool
}
cx_host ..|> cd_host : implements
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 4 · Code · Captures

```plantuml
@startuml
title 4 · Code · Captures
skinparam classAttributeIconSize 0
class "Captures" as cx_captures <<Swift>> {
  +begin(step) -> CaptureSession?
  +finish(session) -> CaptureArtifact
  newest 20 per work item
}
class "Experts" as cx_dispatch <<Swift>> {
  +static dispatch(workId, node, kind, title, instructions, model, ...) -> typed JSON
  -route() // Models.choice, Quota, Router.best/route
  -checkBudget()
  +control(workId)  // pause/cancel
}
class "CaptureSession" as cd_cap <<Swift final class (0.4.0)>> {
  CaptureLimits / CapturePrivacy
  CaptureEvent(id), CaptureLink, CaptureWhy
  -> CaptureArtifact (Codable)
  CaptureExpectations
}
cx_dispatch --> cx_captures : begin/finish
cx_captures *-- cd_cap : wraps
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 1 · System context · SwilChain

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Component.puml
LAYOUT_LEFT_RIGHT()
title 1 · System context · SwilChain
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
System(swilchain, "SwilChain", "Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies; Studio is its first client.")
Person(extdev, "Framework consumer", "[ASSUMPTION] Any Swift developer who imports the public SwilChain package into their own macOS app. Not drawn in the source diagram; implied by the public repo and the plain-import consumer check.")
System_Ext(studio, "azarga Studio", "Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server.")
System_Ext(x_github, "GitHub", "Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases).", $tags="indirect")
Rel(extdev, swilchain, "Imports library products", "SwiftPM")
Rel(studio, swilchain, "Built on 12 of 13 products, pinned exact 0.4.0", "SwiftPM")
Rel(studio, x_ghmcp, "Proxies github_* tools", "MCP JSON-RPC stdio")
Rel(x_ghmcp, x_github, "Calls GitHub API", "HTTPS REST/GraphQL")
Rel(x_github, swilchain, "Runs CI and publishes tagged releases", "GitHub Actions, macOS runners", $tags="async")
Rel(swilchain, x_fm, "Generates on-device completions", "FoundationModels (macOS 26)")
SHOW_LEGEND()
@enduml
```

### 2 · Containers · SwilChain

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Component.puml
LAYOUT_LEFT_RIGHT()
title 2 · Containers · SwilChain
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Container_Ext(st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
System_Ext(x_github, "GitHub", "Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
System_Boundary(boundary, "SwilChain") {
  Container(sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore; providers and integrations are separate products.")
  Container(sc_examples, "Examples", "SwiftPM executable target", "7 runnable examples: Chat, Declarative, RAG, MCP, A2A, ToolAgent, BuildLogDiagnostics.")
  Container(sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
  Container(sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products; proves the public API works without @testable or SPI.")
  Container(sc_ci, "ci.sh", "bash (.github/ci.sh)", "build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26.")
  Container(sc_docc, "DocC archives", "DocC", "[ASSUMPTION] 13 documentation archives, one per product, built by CI; publication target not drawn.")
}
Rel(x_claude, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_codex, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_gemini, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(st_core, sc_lib, "Imports 12 products (@_exported, @_spi(Internal)), exact 0.4.0", "SwiftPM")
Rel(st_core, x_claude, "Spawns agent turn", "child process, stream-json", $tags="async")
Rel(st_core, x_codex, "Spawns agent turn", "child process", $tags="async")
Rel(st_core, x_gemini, "Spawns agent turn", "child process", $tags="async")
Rel(sc_lib, x_claude, "Spawns CLI and parses stream (backends)", "Process + CLIStream", $tags="async")
Rel(sc_lib, x_codex, "Spawns CLI (backends)", "Process + CLIStream", $tags="async")
Rel(sc_lib, x_gemini, "Spawns CLI (backends)", "Process + CLIStream", $tags="async")
Rel(sc_lib, x_fm, "On-device completions (FoundationModelsLLM)", "FoundationModels")
Rel(sc_lib, x_llmapi, "HTTPLLM completions [ASSUMPTION]", "HTTPS")
Rel(sc_examples, sc_lib, "Imports products", "Swift import")
Rel(sc_tests, sc_lib, "Tests every target; FrameworkRulesTests", "swift test")
Rel(sc_tests, sc_examples, "Runs examples as tests", "SwiftPM dependency")
Rel(sc_consumer, sc_lib, "Plain import (all 13)", "SwiftPM path dependency")
Rel(sc_ci, sc_tests, "build -warnings-as-errors, swift test", "bash, swift")
Rel(sc_ci, sc_consumer, "Builds plain-import client", "swift build")
Rel(sc_ci, sc_docc, "Builds 13 DocC archives", "swift package / docc")
Rel(x_github, sc_ci, "Runs on push, PR and tag (macOS 14 + 26)", "GitHub Actions", $tags="async")
SHOW_LEGEND()
@enduml
```

### 3 · Components · SwilChain libraries

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Component.puml
LAYOUT_LEFT_RIGHT()
title 3 · Components · SwilChain libraries
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
Container_Ext(sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products; proves the public API works without @testable or SPI.")
Component_Ext(wiring, "Wiring", "Wiring.swift", "Composition root: the only place framework objects meet Config and DB. Builds A2AServer, KVTaskStore, EmbedderLoader, StudioBackendHost, Sandbox, WebTools, SQLiteRetriever, FilterChain, WebDocumentLoader, Blackboard, KVConversationMemory, RetrieverMemory, SQLiteTracer.")
Component_Ext(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents.")
Component_Ext(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier; builds the prompt; records steps; validates typed output against a strict schema; fails over or tiers up; Experts.control handles owner pause/cancel.")
Component_Ext(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:&#60;project&#62; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
Component_Ext(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends; Providers.get(p).run(RunSpec); Providers.mcpCommand launches the role MCP server.")
Component_Ext(mcpserver, "MCPServer", "MCPServer.swift on SwilChain MCPToolServer", "One role server per run (research / planning / engineer / qa / release); role allow-lists, write-scope checks, audited tool calls.")
Component_Ext(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server; inserts work rows.")
Component_Ext(bridges, "MCP bridges", "XcodeMCP, VSCodeMCP, GitHubMCP (StdioMCP client)", "Proxy xcode_*, vscode_*, github_* tools from external MCP servers into the role server.")
Component_Ext(agenttools, "AgentTools", "AgentTools.swift on SwilChainTools", "file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools); rag_search, repo_*, record tools; apple_* and ui_* produce evidence.")
Component_Ext(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component_Ext(captures, "Captures", "Captures, CaptureFixture, CaptureLive", "Opt-in CaptureSession per step (begin/finish -&#62; CaptureArtifact); CaptureLive serves captures on 127.0.0.1 with a bearer token.")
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
Rel(sc_backends, x_claude, "Spawns claude -p stream-json", "Process + CLIStream", $tags="async")
Rel(sc_backends, x_codex, "Spawns codex exec", "Process + CLIStream", $tags="async")
Rel(sc_backends, x_gemini, "Spawns gemini", "Process + CLIStream", $tags="async")
Rel(sc_fm, x_fm, "Generates on-device", "FoundationModels")
Rel(sc_http, x_llmapi, "HTTPLLM completions [ASSUMPTION]", "HTTPS")
Rel(sc_consumer, sc_core, "Plain import (all 13 products)", "Swift import")
Rel(sched, workflow, "Starts Workflow.run(workId) on a FairScheduler thread", "Swift call", $tags="async")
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
Rel(providers, x_claude, "Spawns agent CLI child process", "Process, stream-json", $tags="async")
Rel(providers, x_codex, "Spawns agent CLI child process", "Process", $tags="async")
Rel(providers, x_gemini, "Spawns agent CLI child process", "Process", $tags="async")
Rel(wiring, sc_a2a, "A2AServer, KVTaskStore", "Swift import")
Rel(wiring, sc_embed, "EmbedderLoader", "Swift import")
Rel(wiring, sc_backends, "StudioBackendHost", "Swift import")
Rel(wiring, sc_tools, "Sandbox, WebTools", "Swift import")
Rel(wiring, sc_rag, "SQLiteRetriever, FilterChain, WebDocumentLoader", "Swift import")
Rel(wiring, sc_memory, "Blackboard, KVConversationMemory, RetrieverMemory", "Swift import")
Rel(wiring, sc_trace, "SQLiteTracer", "Swift import")
Rel(wiring, sc_store, "SQLiteDatabase, SQLiteCheckpointer", "Swift import")
Rel(workflow, sc_agents, "ProductPipeline -&#62; StateGraph", "Swift import")
Rel(experts, sc_agents, "Router.best / route", "Swift import")
Rel(sched, sc_agents, "FairScheduler", "Swift import")
Rel(providers, sc_backends, "Backend typealiases, RetryingBackend", "Swift import")
Rel(mcpserver, sc_mcp, "MCPToolServer", "Swift import")
Rel(ownerside, sc_mcp, "OwnerMCP -&#62; MCPToolServer", "Swift import")
Rel(ownerside, sc_http, "Remote -&#62; HTTPServer", "Swift import")
Rel(bridges, sc_mcp, "MCPClient", "Swift import")
Rel(agenttools, sc_tools, "AgentFiles, AgentTerm (imports SwilChainAgents unused)", "Swift import")
Rel(dbmod, sc_store, "SQLiteDatabase", "Swift import")
Rel(captures, sc_core, "CaptureSession (0.4.0)", "Swift import")
SHOW_LEGEND()
@enduml
```

### 4 · Code · SwilChainCore

```plantuml
@startuml
title 4 · Code · SwilChainCore
skinparam classAttributeIconSize 0
class "LLM" as cd_llm <<Swift protocol>> {
  +id: String
  +complete(CompletionRequest) async throws -> Completion
  +stream(CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error>
}
class "Tool" as cd_tool <<Swift protocol>> {
  +name: String
  +inputSchema: JSONSchema
  +hints: ToolHints
  +call(JSON) async throws -> String
}
class "Retriever / Memory" as cd_ret <<Swift protocols>> {
  +search(RetrievalQuery) async throws -> [Document]
  +embed(text, query) async -> [Float]?
  +remember(MemoryItem) async throws -> String
  +recall(query, scope, k, maxChars) async throws -> [MemoryItem]
}
class "Checkpointer" as cd_ckpt <<Swift protocol>> {
  +load(thread) async throws -> Checkpoint?
  +save(thread, Checkpoint) async throws
}
class "Tracer" as cd_tracer <<Swift protocol>> {
  +openSpan(kind, name, attrs, parent, started) async -> Int
  +closeSpan(id, SpanEnd) async
  Auditor.record(event, actor, scope, run, ref, data)
  KeyValueStore.get/set(key)
}
class "AgentMiddleware" as cd_mw <<Swift protocol>> {
  +beforeLLM / afterLLM
  +beforeTool / afterTool
  +onError(error, attempt, ctx) -> ErrorRecovery
  +onToolFailure(failure, ctx) -> ToolRetryDecision
  Guardrail.check(check, ctx) -> GuardrailVerdict
}
class "AgentBuilder DSL" as cd_build <<Swift result builder>> {
  @resultBuilder AgentBuilder
  MockLLM (scripted model)
  Redactor
  OutputModel (typed output)
}
class "CaptureSession" as cd_cap <<Swift final class (0.4.0)>> {
  CaptureLimits / CapturePrivacy
  CaptureEvent(id), CaptureLink, CaptureWhy
  -> CaptureArtifact (Codable)
  CaptureExpectations
}
class "ToolAgent" as cd_toolagent <<Swift actor>> {
  +respond(AgentInput)
  +stream(AgentInput)
}
class "StateGraph" as cd_graph <<Swift final class>> {
  +init(nodes, asyncNodes, routes)
  +start(thread, initial) -> Checkpoint
  +run(thread, from, attrs) -> JSON
  +resume(thread, initial, attrs) -> JSON
}
class "SQLiteCheckpointer" as cd_sqlckpt <<Swift>> {
  +load(thread)
  +save(thread, checkpoint)
}
class "SQLiteTracer" as cd_sqltracer <<Swift>> {
  +openSpan(...)
  +closeSpan(...)
}
class "Captures" as cx_captures <<Swift>> {
  +begin(step) -> CaptureSession?
  +finish(session) -> CaptureArtifact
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
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 4 · Code · SwilChainStore

```plantuml
@startuml
title 4 · Code · SwilChainStore
skinparam classAttributeIconSize 0
class "SQLiteDatabase" as cd_sqlite <<Swift class over sqlite3>> {
  +exec / query(sql, params)
}
class "SQLiteCheckpointer" as cd_sqlckpt <<Swift>> {
  +load(thread)
  +save(thread, checkpoint)
}
class "Checkpointer" as cd_ckpt <<Swift protocol>> {
  +load(thread) async throws -> Checkpoint?
  +save(thread, Checkpoint) async throws
}
class "SQLiteTracer" as cd_sqltracer <<Swift>> {
  +openSpan(...)
  +closeSpan(...)
}
cd_sqlckpt ..|> cd_ckpt : implements
cd_sqlckpt --> cd_sqlite : stores in
cd_sqltracer --> cd_sqlite : stores in
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 4 · Code · SwilChainTrace

```plantuml
@startuml
title 4 · Code · SwilChainTrace
skinparam classAttributeIconSize 0
class "SQLiteTracer" as cd_sqltracer <<Swift>> {
  +openSpan(...)
  +closeSpan(...)
}
class "Tracer" as cd_tracer <<Swift protocol>> {
  +openSpan(kind, name, attrs, parent, started) async -> Int
  +closeSpan(id, SpanEnd) async
  Auditor.record(event, actor, scope, run, ref, data)
  KeyValueStore.get/set(key)
}
class "SQLiteDatabase" as cd_sqlite <<Swift class over sqlite3>> {
  +exec / query(sql, params)
}
cd_sqltracer ..|> cd_tracer : implements
cd_sqltracer --> cd_sqlite : stores in
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 4 · Code · SwilChainBackends

```plantuml
@startuml
title 4 · Code · SwilChainBackends
skinparam classAttributeIconSize 0
class "AgentBackend" as cd_backend <<Swift protocol>> {
  +name: String
  +run(RunSpec, onSession) async throws -> RunResult
}
class "BackendHost" as cd_host <<Swift protocol>> {
  +binary(backend) -> String
  +settings(backend) -> BackendSettings
  +nativeTools(RunSpec) -> Set<String>
  +mcpCommand(role, project, run, actor) -> MCPLaunch
  +extraMCPServers() -> [JSON]
  +isCancelled(run) throws -> Bool
}
class "RetryingBackend" as cd_retry <<Swift struct>> {
  +init(inner: SyncAgentBackend, host: BackendHost)
  +run(RunSpec, onSession) async throws -> RunResult
}
class "CLI backends" as cd_clib <<ClaudeCodeBackend, CodexBackend, GeminiBackend>> {
  +run(RunSpec, onSession) -> RunResult
}
class "Experts" as cx_dispatch <<Swift>> {
  +static dispatch(workId, node, kind, title, instructions, model, ...) -> typed JSON
  -route() // Models.choice, Quota, Router.best/route
  -checkBudget()
  +control(workId)  // pause/cancel
}
class "StudioBackendHost" as cx_host <<Swift>> {
  +binary(backend) -> String
  +mcpCommand(role, project, run, actor) -> MCPLaunch
  +isCancelled(run) throws -> Bool
}
cd_retry ..|> cd_backend : implements and wraps inner
cd_retry --> cd_host : reads settings
cd_clib ..|> cd_backend : implements
cd_clib --> cd_host : binary, mcpCommand
cx_dispatch --> cd_retry : runs RunSpec
cx_host ..|> cd_host : implements
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 4 · Code · SwilChainAgents

```plantuml
@startuml
title 4 · Code · SwilChainAgents
skinparam classAttributeIconSize 0
class "Agent" as cd_agent <<Swift protocol>> {
  +name: String
  +respond(AgentInput) async throws -> AgentOutput
  +stream(AgentInput) -> AsyncThrowingStream<AgentEvent, Error>
}
class "ToolAgent" as cd_toolagent <<Swift actor>> {
  +respond(AgentInput)
  +stream(AgentInput)
}
class "StateGraph" as cd_graph <<Swift final class>> {
  +init(nodes, asyncNodes, routes)
  +start(thread, initial) -> Checkpoint
  +run(thread, from, attrs) -> JSON
  +resume(thread, initial, attrs) -> JSON
}
class "Router" as cd_router <<Swift enum + RouterAgent actor>> {
  +best(...) / route(...)
  RouteVerdict
  RouterAgent(name, agents, judge)
}
class "FairScheduler" as cd_fair <<Swift actor>> {
  +init(maxParallel, threadPrefix, stackSize)
  +pick(n, from: [Job], claim) -> [Job]
  +start(Job, body)
  +reap() -> Int
}
class "LLM" as cd_llm <<Swift protocol>> {
  +id: String
  +complete(CompletionRequest) async throws -> Completion
  +stream(CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error>
}
class "Tool" as cd_tool <<Swift protocol>> {
  +name: String
  +inputSchema: JSONSchema
  +hints: ToolHints
  +call(JSON) async throws -> String
}
class "AgentMiddleware" as cd_mw <<Swift protocol>> {
  +beforeLLM / afterLLM
  +beforeTool / afterTool
  +onError(error, attempt, ctx) -> ErrorRecovery
  +onToolFailure(failure, ctx) -> ToolRetryDecision
  Guardrail.check(check, ctx) -> GuardrailVerdict
}
class "Checkpointer" as cd_ckpt <<Swift protocol>> {
  +load(thread) async throws -> Checkpoint?
  +save(thread, Checkpoint) async throws
}
class "Tracer" as cd_tracer <<Swift protocol>> {
  +openSpan(kind, name, attrs, parent, started) async -> Int
  +closeSpan(id, SpanEnd) async
  Auditor.record(event, actor, scope, run, ref, data)
  KeyValueStore.get/set(key)
}
class "ProductPipeline" as cx_pipeline <<Swift enum/struct>> {
  +routes: [String: Set<String>]  // 16 nodes
  +entry(kind) -> node
  +run(workId)  // Workflow.run
}
class "Experts" as cx_dispatch <<Swift>> {
  +static dispatch(workId, node, kind, title, instructions, model, ...) -> typed JSON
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
legend right
  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses
endlegend
@enduml
```

### 0 · System landscape

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Component.puml
LAYOUT_LEFT_RIGHT()
title 0 · System landscape
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Person(extdev, "Framework consumer", "[ASSUMPTION] Any Swift developer who imports the public SwilChain package into their own macOS app. Not drawn in the source diagram; implied by the public repo and the plain-import consumer check.")
System(studio, "azarga Studio", "Local, owner-supervised AI game/app studio. Turns queued work items into verified, approved releases by running a checkpointed 16-node pipeline whose agent steps are delegated to Claude, Codex or Gemini CLIs, each restricted to a role MCP server.")
System(swilchain, "SwilChain", "Swift agent framework: one library product per concept (models, tools, retrieval, memory, agents, tracing, storage, MCP, A2A, HTTP). Core has zero third-party dependencies; Studio is its first client.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
System_Ext(x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
System_Ext(x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
System_Ext(x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
System_Ext(x_fm, "Apple Foundation Models", "On-device Apple language model used by SwilChainFoundationModels (FoundationModelsLLM). Studio does not use it.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools.")
System_Ext(x_devices, "Test devices", "Real devices used by DeviceRun for acceptance proof (no agent involved).")
System_Ext(x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
System_Ext(x_ghmcp, "github-mcp-server", "GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases).")
System_Ext(x_github, "GitHub", "Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak.")
System_Ext(x_steam, "Steam", "Release target for desktop games (drawn with App Store Connect).")
System_Ext(x_a2a, "Remote A2A client", "[ASSUMPTION] Another agent or remote tool that submits A2A tasks which become work rows (diagram lane 1 'A2A task'). Identity not drawn.")
Rel(owner, studio, "Queues work, approves releases, inspects runs", "SwiftUI app / studio CLI / owner MCP")
Rel(studio, owner, "Sends approval requests and failure notices", "Notify (macOS notification [ASSUMPTION])", $tags="async")
Rel(owner, x_claude, "Works with the game-studio plugin and owner tools", "Claude Code session")
Rel(extdev, swilchain, "Imports library products", "SwiftPM")
Rel(studio, swilchain, "Built on 12 of 13 products, pinned exact 0.4.0", "SwiftPM")
Rel(studio, x_claude, "Spawns agent turns", "child process, stream-json stdout", $tags="async")
Rel(studio, x_codex, "Spawns agent turns; installs skills", "child process (exec / app-server)", $tags="async")
Rel(studio, x_gemini, "Spawns agent turns", "child process", $tags="async")
Rel(x_claude, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_codex, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_gemini, studio, "Calls role-scoped tools", "MCP JSON-RPC over stdio")
Rel(x_claude, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_codex, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(x_gemini, x_llmapi, "Requests model completions", "HTTPS [ASSUMPTION]")
Rel(studio, x_xcode, "Builds, tests, installs; proxies xcode_* tools", "xcodebuild/simctl/devicectl; MCP stdio")
Rel(x_xcode, x_devices, "Installs and launches builds", "devicectl / USB or network")
Rel(studio, x_vscode, "Proxies vscode_* tools", "MCP [ASSUMPTION: stdio]")
Rel(studio, x_ghmcp, "Proxies github_* tools", "MCP JSON-RPC stdio")
Rel(x_ghmcp, x_github, "Calls GitHub API", "HTTPS REST/GraphQL")
Rel(studio, x_asc, "Uploads approved releases (live upload not yet selected)", "ASC API [ASSUMPTION]", $tags="async")
Rel(studio, x_steam, "Uploads approved releases", "Steamworks [ASSUMPTION]", $tags="async")
Rel(x_a2a, studio, "Submits tasks that become work rows", "A2A JSON-RPC over HTTP", $tags="async")
Rel(x_github, swilchain, "Runs CI and publishes tagged releases", "GitHub Actions, macOS runners", $tags="async")
Rel(swilchain, x_fm, "Generates on-device completions", "FoundationModels (macOS 26)")
SHOW_LEGEND()
@enduml
```

### 5 · Dynamic · D1 · Queue and schedule a work item

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Dynamic.puml
LAYOUT_LEFT_RIGHT()
title 5 · Dynamic · D1 · Queue and schedule a work item
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Container_Ext(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
Component(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server; inserts work rows.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
ContainerDb_Ext(st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
Container_Ext(st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve &#60;code&#62;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
Component(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:&#60;project&#62; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents.")
Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier; builds the prompt; records steps; validates typed output against a strict schema; fails over or tiers up; Experts.control handles owner pause/cancel.")
Rel(owner, st_app, "1. Queue work (kind, payload: start / plan / capture)", "SwiftUI")
Rel(st_app, ownerside, "2. Submit work item (same path as OwnerMCP queue_work / A2A task)", "Swift call")
Rel(ownerside, dbmod, "3. INSERT work row", "Swift call")
Rel(dbmod, st_db, "4. Persist work row", "SQLite WAL")
Rel(owner, st_cli, "5. studio run --drain [--wait-quota]", "Terminal")
Rel(st_cli, sched, "6. Scheduler.tick: expire leases (audit lease.expired), Quota.autoRefresh, pick candidates", "Swift call")
Rel(sched, dbmod, "7. Claim repo lease repo:&#60;project&#62;; renew every lease_ttl_s / 3", "Swift call")
Rel(sched, workflow, "8. FairScheduler thread studio-work-* runs Workflow.run(workId)", "Swift call", $tags="async")
Rel(workflow, dbmod, "9. checkpointer.load(wf): resume at saved step, else entry(kind); open root span", "Swift call")
Rel(workflow, experts, "10. StateGraph.run(thread: workId) dispatches agent nodes", "Swift call")
Rel(workflow, dbmod, "11. Checkpoint after every step; on end finished / blocked / waitForQuota, release lease", "Swift call")
SHOW_LEGEND()
@enduml
```

### 5 · Dynamic · D2 · Anatomy of one agent step

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Dynamic.puml
LAYOUT_LEFT_RIGHT()
title 5 · Dynamic · D2 · Anatomy of one agent step
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents.")
Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier; builds the prompt; records steps; validates typed output against a strict schema; fails over or tiers up; Experts.control handles owner pause/cancel.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component(board, "Board & knowledge", "Board, Rag, Lessons, Embed", "Git-blob-bound notes (Blackboard), RAG index, Lessons (RetrieverMemory over RAG), embeddings.")
Component(captures, "Captures", "Captures, CaptureFixture, CaptureLive", "Opt-in CaptureSession per step (begin/finish -&#62; CaptureArtifact); CaptureLive serves captures on 127.0.0.1 with a bearer token.")
Component(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends; Providers.get(p).run(RunSpec); Providers.mcpCommand launches the role MCP server.")
System_Ext(x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
Container_Ext(st_rolemcp, "Role MCP server", "studio mcp --role &#60;role&#62; --project --work; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
Component(mcpserver, "MCPServer", "MCPServer.swift on SwilChain MCPToolServer", "One role server per run (research / planning / engineer / qa / release); role allow-lists, write-scope checks, audited tool calls.")
Component(agenttools, "AgentTools", "AgentTools.swift on SwilChainTools", "file_* (AgentFiles, write scope), term_* (AgentTerm pty inside macOS Sandbox), web_* (WebTools); rag_search, repo_*, record tools; apple_* and ui_* produce evidence.")
ContainerDb_Ext(st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
ContainerDb_Ext(st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
Rel(workflow, experts, "1. Experts.dispatch(workId, node, kind, title, instructions, schema)", "Swift call")
Rel(experts, dbmod, "2. Reuse steps row node:attempt if done; checkBudget; route() via Models.choice, Quota, Router (QA avoids builder's provider)", "Swift call")
Rel(experts, board, "3. Prompt context: Lessons (RetrieverMemory over RAG), Board notes, criteria ids, write scope", "Swift call")
Rel(experts, dbmod, "4. INSERT steps(running), audit agent.start, Spans.open", "Swift call")
Rel(experts, captures, "5. Captures.begin (opt-in CaptureSession)", "Swift call")
Rel(experts, providers, "6. Providers.get(p).run(RunSpec) through RetryingBackend", "Swift call")
Rel(providers, x_claude, "7. Spawn claude -p stream-json; save session_id live for resume", "child process", $tags="async")
Rel(x_claude, st_rolemcp, "8. Launch studio mcp --role &#60;role&#62; --project --work; call tools", "MCP JSON-RPC stdio")
Rel(st_rolemcp, mcpserver, "9. Start role server; enforce allow-list", "Swift call")
Rel(mcpserver, agenttools, "10. file_* / term_* / rag_search / apple_* with write-scope check", "Swift call")
Rel(agenttools, st_repo, "11. Files, commands, builds in workdir", "filesystem, pty")
Rel(mcpserver, dbmod, "12. Audit each call with redacted args (hash chain)", "Swift call")
Rel(experts, captures, "13. Captures.finish -&#62; CaptureArtifact; Spans.tools / retries / close (usage, cost, model)", "Swift call")
Rel(captures, st_caps, "14. Write step-M.json + .meta.json (newest 20)", "JSON files")
Rel(experts, dbmod, "15. model.validate (strict schema) ok: steps done, Board.record, Adaptive outcome; typed JSON returned to node", "Swift call")
SHOW_LEGEND()
@enduml
```

### 5 · Dynamic · D3 · Failure and retry paths

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Dynamic.puml
LAYOUT_LEFT_RIGHT()
title 5 · Dynamic · D3 · Failure and retry paths
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Component(experts, "Experts / Models / Adaptive", "Experts.swift", "Experts.dispatch: deterministic router for specialist, provider and tier; builds the prompt; records steps; validates typed output against a strict schema; fails over or tiers up; Experts.control handles owner pause/cancel.")
Component(providers, "Providers", "Providers.swift", "Typealiases Claude/Codex/Gemini/Retrying/Sim to SwilChain backends; Providers.get(p).run(RunSpec); Providers.mcpCommand launches the role MCP server.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents.")
Component(proof, "Proof & verification", "Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification", "Proof ledger per acceptance criterion vs candidate sha; runChecks (Apple.build/test or owner Checks.run) -&#62; evidence rows; DeviceRun on real devices; Learn classifier + routing labels; QA findings.")
Component(misc, "Project ops", "Projects, Git, Apple, Simulator, Sync, AIMem, Setup, Restore", "Project registry, Git.commit with Studio-Work/Studio-Node trailers (revert partial edits on blocked fix), Apple build/test, simulator control, sync, shared memory, setup, restore points.")
Component(approvals, "Approvals & Release", "Approvals, Release, Notify, AppStoreConnect", "Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Component(sched, "Scheduler + Quota", "Scheduler.swift on SwilChain FairScheduler", "run --drain tick: expires leases, Quota.autoRefresh, picks candidates, claims repo lease repo:&#60;project&#62; (renewed every lease_ttl_s/3), one group per project, maxParallel threads studio-work-*. Records failures and provider rate-limit readings.")
Rel(experts, providers, "1. run(RunSpec) returns throttled or needs sign-in", "Swift call")
Rel(experts, dbmod, "2. steps throttled; audit provider.switched", "Swift call")
Rel(experts, providers, "3. Retry on next provider, or tier up after a failed strict-schema validation", "Swift call")
Rel(workflow, dbmod, "4. No provider left: waitForQuota(until) sets not_before; lease released", "Swift call")
Rel(workflow, proof, "5. verify: runChecks fails -&#62; route to debug (bounded by debug_rounds)", "Swift call")
Rel(workflow, experts, "6. debug step (root cause first), then re-verify", "Swift call")
Rel(workflow, misc, "7. Blocked fix: revert partial edits", "Swift call")
Rel(workflow, approvals, "8. give_up / qa_unresolved: Notify.send", "Swift call")
Rel(approvals, owner, "9. Failure notice", "Notify", $tags="async")
Rel(sched, dbmod, "10. Scheduler.recordFailure; a restart resumes from checkpoint and reused steps spend nothing", "Swift call")
SHOW_LEGEND()
@enduml
```

### 5 · Dynamic · D4 · Acceptance, owner gate and release

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Dynamic.puml
LAYOUT_LEFT_RIGHT()
title 5 · Dynamic · D4 · Acceptance, owner gate and release
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Component(workflow, "Workflow / ProductPipeline", "Workflow.swift (988 loc), ProductPipeline.swift", "Step bodies and routes of the 16-node pipeline on a checkpointed SwilChain StateGraph; resumes at the saved next step; does every check, commit, record and release call around agents.")
Component(proof, "Proof & verification", "Proof, DeviceRun, Learn, InfoPlistAudit, Checks, Verification", "Proof ledger per acceptance criterion vs candidate sha; runChecks (Apple.build/test or owner Checks.run) -&#62; evidence rows; DeviceRun on real devices; Learn classifier + routing labels; QA findings.")
System_Ext(x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools.")
Component(dbmod, "DB", "DB.swift on SQLiteDatabase", "Schema and access for studio.db: audit hash chain, leases, wf checkpoints, spans, routing.")
Component(approvals, "Approvals & Release", "Approvals, Release, Notify, AppStoreConnect", "Digest-bound approval requests (build + metadata digest), idempotent Release.execute (dry-run unless approved), Release.manifest, owner notifications.")
Person(owner, "Owner", "Solo studio owner and developer. Queues work (product, feature, fix, release, qa, small fix), answers digest-bound release approvals, inspects diagnostics, and maintains SwilChain.")
Container_Ext(st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
Component(ownerside, "Owner access", "OwnerMCP, StudioAgent, ChatBot, A2A, Remote", "Owner MCP tools (queue_work, approvals, diagnostics), chat, A2A task intake and the Remote HTTP server; inserts work rows.")
System_Ext(x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak.")
Rel(workflow, proof, "1. acceptance_gate: Proof.ledger per criterion vs candidate sha", "Swift call")
Rel(proof, x_xcode, "2. DeviceRun on ready iPhone / iPad / this Mac (no agent)", "devicectl")
Rel(proof, dbmod, "3. evidence (device); failed proof routes to debug", "Swift call")
Rel(workflow, approvals, "4. package: Release.manifest; gate: Approvals.request bound to build + metadata digest", "Swift call")
Rel(approvals, owner, "5. Approval request + Notify", "Notify", $tags="async")
Rel(owner, st_app, "6. Approve in app (or studio approve &#60;code&#62;)", "SwiftUI")
Rel(st_app, ownerside, "7. Record approval", "Swift call")
Rel(ownerside, dbmod, "8. approvals row (digest-checked)", "Swift call")
Rel(workflow, approvals, "9. release: Release.execute (idempotent; dry-run unless approved)", "Swift call")
Rel(approvals, x_asc, "10. Upload (service simulator for soak; live ASC not yet selected)", "ASC API [ASSUMPTION]", $tags="async")
Rel(approvals, dbmod, "11. evidence, decisions, approvals, audit", "Swift call")
SHOW_LEGEND()
@enduml
```

### 5 · Dynamic · D5 · Explain a run from recorded evidence

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Dynamic.puml
LAYOUT_LEFT_RIGHT()
title 5 · Dynamic · D5 · Explain a run from recorded evidence
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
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
SHOW_LEGEND()
@enduml
```

### 5 · Dynamic · D6 · SwilChain CI verification

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Dynamic.puml
LAYOUT_LEFT_RIGHT()
title 5 · Dynamic · D6 · SwilChain CI verification
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
System_Ext(x_github, "GitHub", "Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
Container(sc_ci, "ci.sh", "bash (.github/ci.sh)", "build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26.")
Container(sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
Container(sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore; providers and integrations are separate products.")
Container(sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products; proves the public API works without @testable or SPI.")
Container(sc_docc, "DocC archives", "DocC", "[ASSUMPTION] 13 documentation archives, one per product, built by CI; publication target not drawn.")
Rel(x_github, sc_ci, "1. Run on push / PR / tag", "GitHub Actions", $tags="async")
Rel(sc_ci, sc_tests, "2. swift build --build-tests -warnings-as-errors; swift test", "bash, swift")
Rel(sc_tests, sc_lib, "3. Per-module tests + FrameworkRulesTests", "swift test")
Rel(sc_ci, sc_consumer, "4. Build plain-import client", "swift build")
Rel(sc_consumer, sc_lib, "5. Import all 13 products", "SwiftPM")
Rel(sc_ci, sc_docc, "6. Build 13 DocC archives", "docc")
SHOW_LEGEND()
@enduml
```

### 6 · Deployment · Production · Owner's Mac (local only)

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Deployment.puml
LAYOUT_LEFT_RIGHT()
title 6 · Deployment · Production · Owner's Mac (local only)
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Deployment_Node(b_mac, "Owner's Mac", "macOS 14+ (Apple silicon [ASSUMPTION])", "Single workstation; no cloud hosting, VPC, load balancer, CDN or DNS.") {
  Node(n_n_kc, "CLI credential stores", "Keychain / CLI config [ASSUMPTION]", "Provider sign-ins owned by each agent CLI; Studio stores no API keys [ASSUMPTION].")
  Deployment_Node(b_n_app, "Studio.app process", "SwiftUI app", "") {
    Container(i_n_app_st_app, "Studio App", "SwiftUI macOS app", "Owner UI: Diagnostics, Components, Guide, Terminal, Files, Metal backdrop. Queues work, answers approvals, shows runs. 7.2k loc in 10 files.")
    Container(i_n_app_st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  }
  Deployment_Node(b_n_cli, "studio CLI processes", "run --drain, serve, owner MCP", "") {
    Container(i_n_cli_st_cli, "studio CLI", "Swift executable (CLI.swift, 692 loc)", "Command surface: run --drain [--wait-quota], approve &#60;code&#62;, diag, mcp --role, serve, aimem. One command array at the Swift type-checker limit.")
    Container(i_n_cli_st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  }
  Deployment_Node(b_n_agent, "Agent CLI child processes", "one per agent step, up to maxParallel", "") {
    System_Ext(i_n_agent_x_claude, "Claude Code CLI", "Anthropic's agent CLI. Spawned per agent step; streams events, usage and session id; calls the role MCP server for tools. Also hosts the game-studio plugin and owner MCP sessions.")
    System_Ext(i_n_agent_x_codex, "Codex CLI", "OpenAI's agent CLI, spawned per agent step as an alternative provider. Receives Claude-format skills/agents via install_codex.py.")
    System_Ext(i_n_agent_x_gemini, "Gemini CLI", "Google's agent CLI, third provider for agent steps.")
  }
  Deployment_Node(b_n_role, "Role MCP server processes", "one per agent step", "") {
    Container(i_n_role_st_rolemcp, "Role MCP server", "studio mcp --role &#60;role&#62; --project --work; MCP JSON-RPC stdio", "Child process of each agent CLI, one per run. Exposes only the role's allow-listed tools (research / planning / engineer / qa / release), checks write scope and audits every call with redacted args.")
    Container(i_n_role_st_core, "StudioCore", "Swift 6 library (16.1k loc, 71 files)", "All Studio logic, linked into the app, the CLI and the role MCP server. Imports 12 SwilChain products through Exports.swift (@_exported, @_spi(Internal)).")
  }
  Deployment_Node(b_n_fs, "~/.game-studio", "APFS", "") {
    ContainerDb(i_n_fs_st_db, "studio.db", "SQLite (WAL) via SwilChainStore SQLiteDatabase", "System of record: work, wf (StateGraph checkpoints), steps, spans, audit (hash chain), evidence, decisions, approvals, leases, kv, board, routes, rag index (FTS5 + vectors).")
    ContainerDb(i_n_fs_st_caps, "Capture artifacts", "JSON files: captures/work-N/step-M.json + .meta.json", "Opt-in CaptureArtifact per agent step: events, causal links, retries, cost. Newest 20 kept per work item.")
    ContainerDb(i_n_fs_st_home, "Studio home", "Directory ~/.game-studio (GAME_STUDIO_HOME)", "Root for config, preferences, studio.db and captures. Tests switch it with the env var. Framework targets never read it.")
  }
  Deployment_Node(b_n_proj, "Project workdirs", "APFS + git", "") {
    ContainerDb(i_n_proj_st_repo, "Project workdir", "git working tree", "The game/app being built: work branches, Studio-Work / Studio-Node commit trailers, files written inside the step's write scope.")
  }
  Deployment_Node(b_n_cc, "Claude Code / Codex config", "~/.claude, ~/.codex [ASSUMPTION]", "") {
    Container(i_n_cc_st_plugin, "game-studio plugin", "Claude Code plugin format (plugins/game-studio)", "14 skills, 7 gs-* agents, hooks, templates (apple, swift, godot, project) loaded by Claude Code; mirrored to Codex.")
    Container(i_n_cc_st_gs, "gs scripts", "python3 / bash", "Plugin helpers: gstate.py state, build, notarize, uploads.")
    ContainerDb(i_n_cc_st_gsstate, "Plugin state", "JSON file .game/state.json", "Plugin-side project state, separate from studio.db (loose end 9).")
    Container(i_n_cc_st_instcodex, "Codex sync", "install_codex.py + studio aimem", "Keeps Claude Code and Codex in sync: installs the plugin's skills/agents and shared memory into Codex.")
  }
  Deployment_Node(b_n_tools, "Developer tools", "Xcode.app, VS Code, github-mcp-server", "") {
    System_Ext(i_n_tools_x_xcode, "Xcode toolchain", "Builds, tests, installs and launches Apple targets; Xcode's MCP bridge exposes xcode_* tools.")
    System_Ext(i_n_tools_x_vscode, "VS Code + studio-mcp extension", "Editor whose extension exposes vscode_* tools (symbols, diagnostics, definitions) to Studio over MCP.")
    System_Ext(i_n_tools_x_ghmcp, "github-mcp-server", "GitHub's MCP server; provides github_* tools (issues, PRs, actions, releases).")
  }
}
Deployment_Node(b_n_dev, "iPhone / iPad", "iOS / iPadOS", "") {
  System_Ext(i_n_dev_x_devices, "Test devices", "Real devices used by DeviceRun for acceptance proof (no agent involved).")
}
Deployment_Node(b_n_cloud, "Internet SaaS", "HTTPS", "Third-party hosted services.") {
  Deployment_Node(b_n_llm, "Model provider clouds", "Anthropic / OpenAI / Google", "") {
    System_Ext(i_n_llm_x_llmapi, "Model provider APIs", "[ASSUMPTION] Hosted model APIs (Anthropic, OpenAI, Google) that the agent CLIs call; also any OpenAI-compatible endpoint reached by HTTPLLM. Not drawn in the source diagram.")
  }
  Deployment_Node(b_n_gh, "GitHub", "github.com", "") {
    System_Ext(i_n_gh_x_github, "GitHub", "Hosts both repos; runs SwilChain CI (.github/ci.sh on macOS runners) and publishes releases from tags.")
  }
  Deployment_Node(b_n_store, "Distribution", "App Store Connect, Steam", "") {
    System_Ext(i_n_store_x_asc, "App Store Connect", "Release target for Apple builds. Live upload is not yet selected; Release.execute uses a service simulator for soak.")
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
Rel(i_n_app_st_core, i_n_agent_x_claude, "Spawns agent turn", "child process, stream-json", $tags="async")
Rel(i_n_cli_st_core, i_n_agent_x_claude, "Spawns agent turn", "child process, stream-json", $tags="async")
Rel(i_n_role_st_core, i_n_agent_x_claude, "Spawns agent turn", "child process, stream-json", $tags="async")
Rel(i_n_app_st_core, i_n_agent_x_codex, "Spawns agent turn", "child process", $tags="async")
Rel(i_n_cli_st_core, i_n_agent_x_codex, "Spawns agent turn", "child process", $tags="async")
Rel(i_n_role_st_core, i_n_agent_x_codex, "Spawns agent turn", "child process", $tags="async")
Rel(i_n_app_st_core, i_n_agent_x_gemini, "Spawns agent turn", "child process", $tags="async")
Rel(i_n_cli_st_core, i_n_agent_x_gemini, "Spawns agent turn", "child process", $tags="async")
Rel(i_n_role_st_core, i_n_agent_x_gemini, "Spawns agent turn", "child process", $tags="async")
Rel(i_n_agent_x_claude, i_n_role_st_rolemcp, "Launches (Providers.mcpCommand) and calls role tools", "MCP JSON-RPC stdio")
Rel(i_n_agent_x_codex, i_n_role_st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(i_n_agent_x_gemini, i_n_role_st_rolemcp, "Launches and calls role tools", "MCP JSON-RPC stdio")
Rel(i_n_role_st_rolemcp, i_n_proj_st_repo, "Writes files, runs commands and builds in write scope", "filesystem, pty")
Rel(i_n_role_st_rolemcp, i_n_fs_st_db, "Audits tool calls; rag_search; records", "SQLite WAL")
Rel(i_n_role_st_rolemcp, i_n_tools_x_xcode, "apple_build/test/install_launch; xcode_* via mcpbridge", "xcodebuild/simctl/devicectl; MCP stdio")
Rel(i_n_role_st_rolemcp, i_n_tools_x_vscode, "vscode_* tools", "MCP")
Rel(i_n_role_st_rolemcp, i_n_tools_x_ghmcp, "github_* tools", "MCP stdio")
Rel(i_n_app_st_core, i_n_tools_x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(i_n_cli_st_core, i_n_tools_x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(i_n_role_st_core, i_n_tools_x_xcode, "Runs checks and DeviceRun", "xcodebuild, simctl, devicectl")
Rel(i_n_app_st_core, i_n_store_x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION]", $tags="async")
Rel(i_n_cli_st_core, i_n_store_x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION]", $tags="async")
Rel(i_n_role_st_core, i_n_store_x_asc, "Release.execute (dry-run unless approved)", "ASC API [ASSUMPTION]", $tags="async")
Rel(i_n_app_st_core, i_n_store_x_steam, "Release.execute", "Steamworks [ASSUMPTION]", $tags="async")
Rel(i_n_cli_st_core, i_n_store_x_steam, "Release.execute", "Steamworks [ASSUMPTION]", $tags="async")
Rel(i_n_role_st_core, i_n_store_x_steam, "Release.execute", "Steamworks [ASSUMPTION]", $tags="async")
Rel(i_n_agent_x_claude, i_n_cc_st_plugin, "Loads skills, agents, hooks", "Claude Code plugin")
Rel(i_n_cc_st_plugin, i_n_cc_st_gs, "Runs helper scripts", "python3 / bash")
Rel(i_n_cc_st_gs, i_n_cc_st_gsstate, "Reads/writes plugin state", "JSON file")
Rel(i_n_cc_st_gs, i_n_tools_x_xcode, "Builds and notarizes", "xcodebuild/notarytool [ASSUMPTION]")
Rel(i_n_cc_st_instcodex, i_n_agent_x_codex, "Installs plugin skills/agents and shared memory", "python3, file copy")
Rel(i_n_agent_x_claude, n_n_kc, "Reads provider sign-in", "Keychain / file [ASSUMPTION]")
Rel(i_n_agent_x_codex, n_n_kc, "Reads provider sign-in", "Keychain / file [ASSUMPTION]")
SHOW_LEGEND()
@enduml
```

### 6 · Deployment · CI · SwilChain on GitHub Actions

```plantuml
@startuml
!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Deployment.puml
LAYOUT_LEFT_RIGHT()
title 6 · Deployment · CI · SwilChain on GitHub Actions
AddRelTag("async", $lineStyle = DashedLine())
AddElementTag("indirect", $borderStyle = DashedLine(), $legendText = "indirect neighbour")
Node(n_gh_rel, "GitHub Releases", "github.com", "Release notes from the CHANGELOG section once tagged CI passes.")
Deployment_Node(b_gha, "GitHub Actions", "GitHub-hosted macOS runners", "") {
  Deployment_Node(b_r14, "macOS runner", "macOS 14+ [ASSUMPTION: exact image]", "") {
    Container_Ext(i_r14_sc_ci, "ci.sh", "bash (.github/ci.sh)", "build --build-tests -warnings-as-errors, swift test, 13 DocC archives, consumer build, FoundationModels tests on macOS 26.")
    Container_Ext(i_r14_sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
    Container_Ext(i_r14_sc_consumer, "Tests/Consumer", "Separate SwiftPM package", "Plain-import smoke client of all 13 products; proves the public API works without @testable or SPI.")
    Container_Ext(i_r14_sc_examples, "Examples", "SwiftPM executable target", "7 runnable examples: Chat, Declarative, RAG, MCP, A2A, ToolAgent, BuildLogDiagnostics.")
    Container_Ext(i_r14_sc_docc, "DocC archives", "DocC", "[ASSUMPTION] 13 documentation archives, one per product, built by CI; publication target not drawn.")
    Container_Ext(i_r14_sc_lib, "SwilChain libraries", "13 SwiftPM library products, Swift 6", "The framework: one product per concept, linked in-process by clients. Every target depends on SwilChainCore; providers and integrations are separate products.")
  }
  Deployment_Node(b_r26, "macOS 26 runner", "macOS 26", "FoundationModels tests.") {
    Container_Ext(i_r26_sc_tests, "SwilChainTests", "SwiftPM test target", "Per-module tests plus FrameworkRulesTests (no client knowledge, no mutable globals, import lists, dependency graph).")
  }
}
Rel(i_r14_sc_examples, i_r14_sc_lib, "Imports products", "Swift import")
Rel(i_r14_sc_tests, i_r14_sc_lib, "Tests every target; FrameworkRulesTests", "swift test")
Rel(i_r26_sc_tests, i_r14_sc_lib, "Tests every target; FrameworkRulesTests", "swift test")
Rel(i_r14_sc_tests, i_r14_sc_examples, "Runs examples as tests", "SwiftPM dependency")
Rel(i_r26_sc_tests, i_r14_sc_examples, "Runs examples as tests", "SwiftPM dependency")
Rel(i_r14_sc_consumer, i_r14_sc_lib, "Plain import (all 13)", "SwiftPM path dependency")
Rel(i_r14_sc_ci, i_r14_sc_tests, "build -warnings-as-errors, swift test", "bash, swift")
Rel(i_r14_sc_ci, i_r26_sc_tests, "build -warnings-as-errors, swift test", "bash, swift")
Rel(i_r14_sc_ci, i_r14_sc_consumer, "Builds plain-import client", "swift build")
Rel(i_r14_sc_ci, i_r14_sc_docc, "Builds 13 DocC archives", "swift package / docc")
Rel(i_r14_sc_ci, n_gh_rel, "Publishes release after tagged CI passes", "GitHub API", $tags="async")
SHOW_LEGEND()
@enduml
```
