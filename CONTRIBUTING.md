# Contributing to SwilChain

Before changing code, identify the founding principle that needs work and how a caller can verify the outcome.
Once every principle is demonstrated and the required checks pass with zero known blockers, all contributors and
coding agents stop making code changes.

## What you need

- A Mac with macOS 14 or later
- Xcode with a Swift 6 toolchain (`swift --version` should report 6.0 or later). The Command Line Tools alone build the libraries, but they have no XCTest
- For the tests on an iPhone simulator, Xcode with the iOS platform (`xcodebuild -downloadPlatform iOS`). Without it the check compiles for iOS and says so

The framework has no third-party dependencies, and its tests make no network or model calls.

## Verify a checkout

```sh
scripts/check.sh test          # builds with warnings as errors and runs every test, those of the Examples included
scripts/check.sh ios           # the tests again, on an iPhone simulator that is made for this and deleted afterwards
scripts/check.sh all           # every check that a merge needs
```

The checks run on your Mac; there is no hosted CI. `scripts/check.sh` without arguments lists the single ones. For example,
`scripts/check.sh smoke` builds a client that uses plain imports only.

In VS Code, **Terminal > Run Task** lists the same checks and shows their failures in the Problems panel. With the
recommended Swift extension, the **Testing** view runs, debugs and measures the coverage of single tests.

A pull request can merge once `scripts/check.sh all` passes on its last commit. The checks use the Xcode you have selected.
Compilers differ: 0.4.0 built with Swift 6.4, but 6.1.2 crashed on it and 6.3.3 never finished. If you have another Xcode,
check with it too:

```sh
DEVELOPER_DIR=/Applications/Xcode_16.app/Contents/Developer scripts/check.sh test
```

## Reporting a failure

Include the package tag or revision, the public entry point you used, the expected outcome and what you observed.
Existing tests and consumer examples can supply evidence.

## Making a change

Keep the patch scoped to the demonstrated gap. Add or update a test that fails without the fix, run the applicable
checks and record the change under "Unreleased" in [CHANGELOG.md](CHANGELOG.md). Open a pull request against `main`
with the principle, the observed failure and the passing result. The maintainer may land the change through the private
upstream and retains your authorship.

By contributing, you agree that your contribution is licensed under the MIT License that covers this repository.

## Where this code comes from

This repository was extracted from game-producer (`studio/swilchain`, commit `d0c11db`) with its history from the first framework step
(`fw/00-guards`). Earlier history of the code that moved here is in that repository. Studio, the app in
[azarga](https://github.com/0123azhar/azarga), is built on it. A behaviour that only the framework implements is tested here and not there. To try
Studio with your checkout, set `SWILCHAIN_PATH` to it when you build Studio.

## Reporting security problems

Do not open a public issue. Follow [SECURITY.md](SECURITY.md).
