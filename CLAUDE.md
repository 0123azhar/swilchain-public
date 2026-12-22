# SwilChain

Swift agent framework (SwiftPM, macOS 14+, no third-party dependencies), one library per concept. Its first client is the
azarga Studio (`0123azhar/azarga`, `studio/app`), which pins a tagged version.

## When development stops

**Development stops as soon as every founding principle below is demonstrated for the documented scope.** This rule
applies to every contributor and coding agent. A release tag identifies a snapshot. Creating or changing a tag has no
effect on the decision.

1. **Check before editing.** For each principle, identify the promised behavior and the test, consumer run or contract
   check that demonstrates it. Reuse evidence for the same code and environment, accounting for uncommitted changes.
   If evidence is missing, run the relevant existing check or record what remains unverified.
2. **Work only on a specific gap.** Before changing code, name the unmet principle, the supported scenario it affects
   and the observation that would demonstrate success. Limit the change to that gap and verify it through the caller's
   entry point. Every change must preserve the other principles and the framework contracts below.
3. **Stop at completion.** Record the evidence for each principle, the required check results and any limits. Once all
   principles are demonstrated, the required checks pass and there are zero known blockers to those outcomes, development
   is complete. Make no further code changes. For later readiness requests, return that decision and its evidence.

Anyone may investigate a credible failure or security report. Code work resumes only if evidence shows a founding
principle or its required verification no longer holds. The same stop rule applies as soon as it is restored. A backlog
item, proposed enhancement or new release number cannot reopen development.

## Founding principles

- **Replaceable parts.** Models, tools, retrieval, memory and agents have distinct Swift protocols. The core has no
  third-party dependencies. Providers and integrations live in separate SwiftPM products so callers import only what they use.
  Verify that a plain-import client can substitute a fixture through the same public protocol as a real implementation.
- **Composition at the call site.** Callers assemble agents declaratively with a result builder or inject the same
  components directly. Typed tool arguments define their schemas. Middleware, guardrails and tracing attach through
  explicit hooks. Streaming exposes execution events, and the asynchronous APIs respect errors and cancellation.
- **Diagnostics explain recorded work.** A developer inspecting a run and a test decoding its saved artifact must get
  the same causes and costs. Follow event identities and recorded dependencies. A tool name, timeline order or guess about
  a model's reasoning cannot explain a retry. Keep capture opt-in, bounded and private by default. Identify missing evidence.
  In the shared fixture, the decoded capture must show why request A retried and why same-name request B ran only once.
- **Acceptance requires evidence at the caller's entry point.** Judge the documented outcome through the public API,
  plain-import consumer or affected client contract. Scripted models and local examples make those checks reproducible.
  Keep the public API small and documented in DocC. Use the examples, consumer smoke check and first-party contract
  tests to verify that callers can use the package as documented.

## Framework contracts and verification

- **Best result first, then the fewest tokens.** Command and script output is one OK/FAIL line plus at most 20 lines.
- **Green before commit:** `scripts/check.sh test` builds with warnings as errors and runs every test.
- **Green before a merge:** `scripts/check.sh all` passes on the last commit of the pull request. It also builds and runs the
  plain-import client in `Tests/Consumer`, builds the 13 DocC archives, compares the public API with the latest release, makes
  sure that the FoundationModels regressions really ran, and repeats the tests that depend on how tasks interleave.
- **Checks run on the owner's Mac.** The repository has no GitHub Actions workflows and gets none, because waiting for hosted
  machines took longer than the checks (owner's decision, 2026-12-22). GitHub only hosts the code, its pull requests and releases.
- **No client knowledge.** A framework target never reads `~/.game-studio`, Studio config or the Studio database, and never
  imports a client module. Configuration is injected through `init` (closures for values read on every call).
  `FrameworkRulesTests` enforces this, the dependency graph in `Package.swift` and the import list per target.
- **No mutable globals:** no stored `static var`, no `nonisolated(unsafe)`. Every target uses Swift 6 language mode.
  Each `@unchecked Sendable` carries `// unchecked: <reason>` and each NSLock, NSCondition or DispatchSemaphore
  carries `// thread-bound: <reason>`.
- **Access:** public API has doc comments and appears in DocC. Internals that first-party clients need are
  `@_spi(Internal) public`, and every file that uses them imports with `@_spi(Internal) import`, because SPI is per file.
- **Persisted data stays bounded:** a component that stores data takes its limits as `init` parameters with defaults.
- **Compatibility:** keep stored keys, DDL, wire formats (MCP JSON-RPC, A2A, HTTP) and error texts stable within a minor
  version. Studio's contract tests (`…ContractTests`, fixtures in `Tests/Fixtures/v1`) check them against each release.
- **Releases:** add changes under "Unreleased" in CHANGELOG.md. A release renames that section on `main`. Then
  `scripts/release.sh <version>` runs every check on that commit, pushes a plain semver tag and publishes the GitHub release
  from that section. Never tag by hand, and never move or reuse a tag, because SwiftPM remembers its revision. Studio owns its
  pin. Never commit secrets.
