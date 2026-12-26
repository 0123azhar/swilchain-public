# Working on SwilChain with an AI agent

Read this first. It holds what earlier sessions had to find out, so that you need neither the whole source nor your own helper scripts.
[CONTRIBUTING.md](CONTRIBUTING.md) has the rules for a change, [README.md](README.md) what the framework does.

## Find code without reading files

- `studio outline Sources ToolRegistry.invoke` prints one declaration with its comment, `studio outline Sources/SwilChainTools/Term.swift` a file's
  declarations with their lines, and `studio outline Sources` every file with its types. The `studio` command is part of
  [Game Studio](https://github.com/0123azhar/azarga): `~/Applications/Game Studio.app/Contents/MacOS/studio`. The outline of this repository is an
  eighth of its source.
- `studio edit` changes files by exact lines from stdin, several at once and all or nothing. `studio handoff` shows what the last session
  left, and `studio session --search TEXT` how an earlier one did something. `studio scratch` is a throwaway studio to try things in. Azarga's
  [AGENTS.md](https://github.com/0123azhar/azarga/blob/main/AGENTS.md) names the rest, instead of helper scripts of your own.
- Without it: `grep -nE "^\s*(@\S+ )*((public|private|static|final) )*(func|struct|class|enum|protocol|extension) " FILE`, then `sed -n 40,80p FILE`.
- Every file begins with one or two lines that say what it is for: `head -2 Sources/*/*.swift`.
- Tests mirror the sources: `Tests/SwilChainTests/<Product>/`. `Support.swift` there has `Base` with a temporary folder `tmp`.

| Product | What is in it |
|---|---|
| SwilChainCore | messages, tools (`Tool`, `FunctionTool`, `ToolDispatch`), JSON, `Sh` (processes), `Rx`, `Files`, guardrails, captures |
| SwilChainTools | `ToolRegistry`, the `file_*` tools (`AgentFiles`, `Outline`), terminal (`Term`, `AgentTerm`), `Sandbox`, web tools |
| SwilChainAgents | tool agents, routers, state graphs, declarative agents |
| SwilChainBackends | Claude Code, Codex, Gemini and the simulated backend; `CLIStream` reads what a CLI prints |
| SwilChainMCP, SwilChainA2A, SwilChainHTTP | protocols and transport |
| SwilChainRAG, SwilChainEmbed, SwilChainMemory, SwilChainStore, SwilChainTrace | retrieval, embeddings, memory, SQLite, tracing |

## Check a change

```sh
swift test -Xswiftc -warnings-as-errors --filter OutlineTests   # while you work: the flags of the check, so nothing is compiled twice
scripts/check.sh test                                           # every test
scripts/check.sh ios                                            # the same on an iPhone simulator of its own; with a class name, only that
scripts/check.sh all --if-new                                   # before a merge: several minutes, so run it in the background, output to a file
```

A check prints one `OK:` or `FAIL:` line and names each failed test with its place. Logs are in `.build/checks`.

1. Write the test first and see it fail. For a fix, take the fix out once more and see the test fail for that reason:
   `studio red "swift test --filter OutlineTests"` does that and puts your files back; `--base main` for a whole branch.
2. Record the change under "Unreleased" in [CHANGELOG.md](CHANGELOG.md).
3. Branch, push, pull request, review, merge. Then `scripts/release.sh X.Y.Z` on `main`, once the changelog and the README name that version. It runs
   every check that has not passed on exactly these files, and makes the tag. A pushed tag is never moved.
4. azarga pins a release. To try both together before one: `SWILCHAIN_PATH=<this folder> swift test` in `azarga/studio/app`, or its `check.sh local`.

## Traps

- **`JSON` is made from `nil`, too.** In a closure that returns `JSON?`, `cond ? nil : x` is `.null`, a value. Write `guard … else { return nil }`.
- **`"\r\n"` is one `Character`.** Count and split lines in `utf8`.
- **Agents write any number and any text.** `offset + limit` overflows, a pattern holds a zero byte, a text nests 60,000 deep. Clamp, and test it.
- **A process can outlive its parent and hold its pipes open.** Use `Sh.run`, which has a timeout and ends what it started, never a bare `Process`.
- **iOS has no `Process`.** What starts a program stands in `#if os(macOS)`, and so does its test. `check.sh test` alone does not notice when that is missing.
- **A test on the simulator that reads below the Mac's `~/Documents` waits for ever**, for a question that nobody sees. Read what a test needs from `Base.tmp`.
- **zsh**: `$CMD` with spaces is not split into words (use a function), a glob without a match ends the command, `status` cannot be assigned.
- **`command | head` ends the command early** when `head` closes the pipe. Write a long output to a file and read its end.
- Products of a build are in `.build/debug/<Product>.o` and `.swiftmodule` (Swift 6.4), so a trial program needs no package:
  `swiftc -I .build/debug trial.swift .build/debug/SwilChainTools.o .build/debug/SwilChainCore.o -o /tmp/trial`.

## This repository is public

No names of private apps ("pilot app"), devices or people, no `/Users/` paths, no keys, in code, tests, commits and pull requests.
