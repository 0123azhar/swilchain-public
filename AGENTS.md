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
