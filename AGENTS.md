# SwilChain

Swift agent framework (SwiftPM, macOS 14+, no third-party dependencies), one library per concept. Its first client is the
azarga Studio (`0123azhar/azarga`, `studio/app`), which pins a tagged version. Everything must work identically
from Claude Code and OpenAI Codex. CLAUDE.md just imports this file.

## Rules for every change
- **Best result first, then the fewest tokens.** Command and script output is one OK/FAIL line plus at most 20 lines.
- **Green before commit:** `swift build --build-tests -Xswiftc -warnings-as-errors` and `swift test`. CI also builds the 13 DocC
  archives and the plain-import client in `Tests/Consumer`, and runs the FoundationModels tests on macOS 26. `.github/ci.sh`
  runs each CI check locally.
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
- **Releases:** add the change under "Unreleased" in CHANGELOG.md. A release renames that section and gets a plain semver tag
  (`0.1.1`, no `v`); once the tag's CI passes, CI publishes the GitHub release from that section. Studio then bumps its pin.
  Pull requests get a report of public API changes since the latest tag. Never commit secrets.

## When the framework is done

**SwilChain 0.3.1 is accepted for public and Studio use within its documented scope.** The release review closed with
zero open release blockers. Maintenance is the default. A request for release status can be answered from that decision.

For future releases, use this definition of done:

1. Before editing, name the user-visible outcome, the supported scenario, and the observation that will show it works.
   Use the README and public API to identify existing promises. The owner sets the scope of new ones.
2. Verify the outcome through the caller's entry point. For an installation change, run the documented consumer example.
   For a compatibility change, exercise the affected existing caller or frozen contract. Run the applicable checks in
   “Rules for every change” above. Keep the release or CI reference and record any unverified environment explicitly.
3. Accept the release when each agreed outcome has evidence, required checks pass, and zero known blockers remain.
   A blocker is a concrete failure of an agreed outcome or required check, or a credible safety, security, or data-integrity
   issue affecting supported use. Investigate a credible report even when a full reproduction is unavailable.
4. On acceptance, report the version, result, and any known limits, then stop. Reuse evidence for the same revision and
   environment. Start further work only for a specific new failure, evidence that a supported platform or dependency
   broke a documented behavior, or an outcome the owner explicitly requests. Scope that work to its trigger.
   A broad request to check readiness should return the existing decision when there is no new evidence.

### Disposition of the 0.3.1 follow-ups

| Follow-up | Decision at acceptance | When to act |
| --- | --- | --- |
| Studio-specific strings and the RAG User-Agent | Preserve the shipped defaults in 0.3.x. | Revisit the affected value when a consumer reports a concrete need or the owner requests a change for a future release. |
| Actual macOS 14 execution | Runtime on the minimum OS remains unverified. | Record a run when a suitable host is available and verification is requested. A failure of documented behavior qualifies for investigation. |
| SwiftPM selection of SDK 14.4 | Direct compiler evidence exists. SwiftPM selection remains unverified. | If verifying SDK selection, retain the actual SwiftPM compiler invocation and the corresponding SDK version. |
| Live FoundationModels inference | Guarded tests passed. A real model reply remains unobserved. | Verify on an available model when requested, or investigate a concrete adapter failure. |
| Studio's dependency pin | Adoption belongs to Studio. | Update through Studio's dependency workflow when the Studio owner schedules it. |

Possible enhancements, comparisons with other frameworks, and previously recorded verification gaps do not by themselves
reopen a release. A new feature starts with its own acceptance criteria.
