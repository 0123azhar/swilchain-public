# Contributing to SwilChain

Before changing code, identify the founding principle that needs work and how a caller can verify the outcome.
Once every principle is demonstrated and the required checks pass with zero known blockers, all contributors and
coding agents stop making code changes. See [when development stops](AGENTS.md#when-development-stops).

## What you need

- A Mac with macOS 14 or later
- Xcode or the Xcode Command Line Tools with a Swift 6 toolchain (`swift --version` should report 6.0 or later)

The framework has no third-party dependencies, and its tests make no network or model calls.

## Verify a checkout

```sh
swift build --build-tests -Xswiftc -warnings-as-errors
swift test                     # includes the Examples target
```

CI runs the same checks through `.github/ci.sh`, which you can run too: `.github/ci.sh smoke` builds a client that uses
plain imports only, and `.github/ci.sh` without arguments lists the others.

In VS Code, **Terminal > Run Task** lists the same checks and shows their failures in the Problems panel. With the
recommended Swift extension, the **Testing** view runs, debugs and measures the coverage of single tests.

A pull request can merge once its `CI passed` check succeeds. CI covers the oldest supported toolchain (Swift 6.0) and the
newest hosted one, which can differ from yours. If a job ends with "The job was not acquired by Runner", GitHub had no Mac
free: rerun the failed jobs, because nothing was tested.

## Reporting a failure

Include the package tag or revision, the public entry point you used, the expected outcome and what you observed.
Existing tests and consumer examples can supply evidence.

## Making a change

Keep the patch scoped to the demonstrated gap. Add or update a test that fails without the fix, run the applicable
checks and record the change under "Unreleased" in [CHANGELOG.md](CHANGELOG.md). Open a pull request against `main`
with the principle, the observed failure and the passing result. The maintainer may land the change through the private
upstream and retains your authorship.

By contributing, you agree that your contribution is licensed under the MIT License that covers this repository.

## Reporting security problems

Do not open a public issue. Follow [SECURITY.md](SECURITY.md).
