# Contributing to SwilChain

Thank you for helping. The working rules for people and coding agents are in [AGENTS.md](AGENTS.md). Read them before larger changes.

## What you need

- A Mac with macOS 14 or later
- Xcode or the Xcode Command Line Tools with a Swift 6 toolchain (`swift --version` should report 6.0 or later)

The framework has no third-party dependencies, and its tests make no network or model calls.

## Check a change

```sh
swift build --build-tests -Xswiftc -warnings-as-errors
swift test                     # includes the Examples target
```

CI runs the same checks through `.github/ci.sh`, which you can run too: `.github/ci.sh smoke` builds a client that uses
plain imports only, and `.github/ci.sh` without arguments lists the others.

## Making a change

- Keep a pull request to one change, and add or update a test that fails without it.
- Add your change under "Unreleased" in [CHANGELOG.md](CHANGELOG.md).
- Public API needs doc comments, because it appears in DocC. Internals that first-party clients need are `@_spi(Internal) public`.
- Keep stored keys, DDL, wire formats and error texts stable within a minor version. Studio's contract tests check them against each release.
- Framework targets never read client configuration or import a client module. `FrameworkRulesTests` enforces this.
- Never commit secrets.

Fork the repository, push a branch and open a pull request against `main`. Include the output lines of the commands above. The maintainer develops in a private upstream and may land your change through it. Your authorship is kept, either as the commit author or as a `Co-authored-by` line.

By contributing, you agree that your contribution is licensed under the MIT License that covers this repository.

## Reporting security problems

Do not open a public issue. Follow [SECURITY.md](SECURITY.md).
