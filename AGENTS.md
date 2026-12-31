# AGENTS.md

## Commands

Build, test and lint through the root Makefile, not by calling the tools directly. Run `make help` to list the targets.

Before committing, run `make format`. Before pushing, run `make lint test-scripts test-host`, plus the `test-*` target for any Swift package you changed.

To run a single test, use `swift test` with a filter from within the package folder:

```bash
cd core && swift test --filter "CoreTests/MyTest"
```

When upgrading Bun, change `packageManager` and `@types/bun` in `host/package.json` to match.

## Architecture

Titan is a macOS desktop app and a daemon, with the majority of the code in SPM packages.
The Xcode project only contains the thin app wrapper.

`titan/`    - root level wrapper
`core/`     - domain library, no UI, and what the app and daemon share
`daemon/`   - the daemon, its command-line client, and the Swift side of the host protocol
`features/` - main app scene and feature modules
`host/`     - TypeScript project for the Harness Host, compiled with Bun
`protocol/` - JSON Schema and example messages for the host protocol

Read the `AGENTS.md` in `daemon/`, `host/` or `features/` before working in that folder.

`core/` must not gain external dependencies for the daemon's sake: the app should never resolve Hummingbird or SwiftNIO.

## Tokens

Never log or print a token, or include one in an error message.

Client and host tokens are separate, and neither works on the other's path. A host runs an agent with shell tools, so never put the client token in its environment.

Tests must never use the real client token file: pass a `ClientTokenFile` in a temporary folder, or set `CFFIXED_USER_HOME` for a child process.

## Diagnostics and logging

Call `reportIssue` for a diagnostic: a programming error, or a state the reporting process can't continue from. An unexpected one fails the test that causes it.

Log everything else worth recording, including failures of something outside the process, such as a host that crashes, a refused registration or a missing host executable.

Neither may contain a token or prompt text. Give `reportIssue` fixed text, and avoid the overload that takes an error, because it includes the error's full description.

Add `IssueReporting` to a package only when it first uses it. `core/` must not depend on `swift-log`.

## Key Patterns

**Standalone modules**: One module per major feature in `features/`. A parent feature may import a child feature it composes, one way only (`WorkflowDashboard` imports `WorkflowCard`). Sibling features never import each other, and `App` does the top-level wiring. `WindowData` is not a feature: it holds only the values that identify windows, so any feature can open another's window with `openWindow(value:)`. `PreviewHarness` is not a feature: it holds the support code for `make screenshot`.

**Dependency injection via [swift-dependencies](https://github.com/pointfreeco/swift-dependencies)**: Calendar, current date (`date.now`), clocks, and UUID generation are injected via `@Dependency`. Override these in tests using `withDependencies { ... }`.

**Testing framework**: Uses Swift Testing (`@Test`, `@Suite` macros), not XCTest

**Host protocol**: The daemon and the TypeScript Harness Host exchange the messages defined in `protocol/host-protocol.schema.json`. Read `protocol/README.md` for the message rules before changing it.

## Screenshots

Use `make screenshot` to check UI changes visually. See `features/AGENTS.md` for opening a single screen.

## Comments

Default to none. Write one only for what the code can't show: a non-obvious constraint, a workaround, or a contract callers must know. State it once, at the declaration, never again at call sites or in tests.

Rationale, rejected alternatives and history go in the commit message or PR.

Ignore the comment density of surrounding code. When changing code, delete comments that no longer earn their place.

`make lint` limits comment length and rejects bare issue references like `#90`. Fix a failure by cutting the comment. For a rare comment that needs the length, put `// lint:allow-long-comment <reason>` directly above it.

## Pull requests

Every PR to `main` needs a release label, which Release Drafter uses to group the release notes: `feature`, `enhancement`, `bug`, `fix`, `maintenance`, `dependencies`, `documentation`, or `skip-changelog` to leave it out. Add `major` as well for a breaking change.
