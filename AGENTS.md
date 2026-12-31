# AGENTS.md

## Commands

Use the Makefile in the root folder.

```bash
make check        # Run the quick checks: lint, scripts and host
make check-all    # Run every check, including the Swift tests and app build
make check-tools  # Check that installed tools match the pinned versions
make build        # Build the Xcode app
make build-host   # Compile the Harness Host to host/dist/harness-host
make test         # Run all tests
make test-daemon  # Test the daemon package
make test-scripts # Test the host protocol generator
make test-host    # Compile, type check and test the host project
make lint         # Check formatting, comments and the host protocol
make format       # Fix formatting
make protocol     # Regenerate the host protocol types from the schema
make screenshot   # Launch the app and save a PNG of its window
```

Run `make format` before committing, and `make check` before pushing.

`make check`, `make check-all`, `make build-host`, `make test`, `make test-host`, `make lint` and `make format` need Bun: `brew install bun`. They fail if its version differs from `packageManager` in `host/package.json`. When upgrading, change `@types/bun` to match.

To run a single test, use `swift test` with a filter from within the package folders:

```bash
cd core && swift test --filter CoreTests
cd core && swift test --filter "CoreTests/MyTest"
```

## Architecture

Titan is a macOS desktop app and a daemon, with the majority of the code in SPM packages.
The Xcode project only contains the thin app wrapper.

`titan/`    - root level wrapper
`core/`     - domain library, no UI, and what the app and daemon share
`daemon/`   - the daemon, its command-line client, and the Swift side of the host protocol
`features/` - main app scene and feature modules
`host/`     - TypeScript project for the Harness Host, compiled with Bun
`protocol/` - JSON Schema and example messages for the host protocol

## Daemon

`titand` serves WebSockets with routes `/client` for clients and `/host` for hosts. `titanctl` is a small utility for talking to `titand`. Both are thin executables, the code lives in the SPMs.

```bash
cd daemon
swift run titand --generate-token  # Listens on TITAN_PORT, default 8482
swift run titanctl status          # In another terminal
```

`TITAN_CLIENT_TOKEN` sets the token for both programs and takes priority. Without it, `--generate-token` keeps a token in `~/Library/Application Support/Titan/client-token`, and clients read it from there. With neither, `titand` refuses to start. Tests must never use the real file: pass a `ClientTokenFile` in a temporary folder, or set `CFFIXED_USER_HOME` for a child process.

`core/` must not gain external dependencies for the daemon's sake: the app should never resolve Hummingbird or SwiftNIO. Never log or print a token.

Client and host tokens are separate, and neither works on the other's path. A host runs an agent with shell tools, so never put the client token in its environment.

## Harness Host

`harness-host` runs one agent session. It dials out to the daemon, registers, takes commands and streams events back. It contains no workflow logic, and exits when its connection closes.

```bash
make build-host
TITAN_HOST_TOKEN=… host/dist/harness-host --daemon ws://127.0.0.1:8482/host --session s1 --driver echo
```

All three arguments are required, and `--daemon` is the full URL including the path. The token comes only from `TITAN_HOST_TOKEN`.

It prints nothing to stdout. Failures put one line on stderr, and so does each ignored message of an unknown type. Stderr must never contain the token or a message's content.

| Exit code | When |
| --- | --- |
| 0 | The daemon closed the connection normally, or the host got SIGTERM or SIGINT |
| 1 | It couldn't connect, was refused, lost the connection, or got a malformed message |
| 2 | Bad launch settings |

A command that fails or arrives at the wrong time gets one `error` event, and the host stays up. It has no prompt queue: the daemon owns ordering, so a prompt during a running turn is refused.

A driver runs the agent behind the `Driver` interface in `host/src/driver.ts`. The host assigns `seq` and `commandId` and sends each command's final event, so drivers never do. The `echo` driver streams the prompt back, for tests.

The host removes the token from `process.env`, but `Bun.spawn` ignores that by default. Pass `env: process.env` when starting any child process, or it inherits the token.

`make test-host` tests the compiled executable against a stub daemon. Running `bun test` directly tests whatever was last built.

## Key Patterns

**Standalone modules**: One module per major feature in `features/`. A parent feature may import a child feature it composes, one way only (`WorkflowDashboard` imports `WorkflowCard`). Sibling features never import each other, and `App` does the top-level wiring. `PreviewHarness` is not a feature: it holds the support code for `make screenshot`.

**Dependency injection via [swift-dependencies](https://github.com/pointfreeco/swift-dependencies)**: Calendar, current date (`date.now`), clocks, and UUID generation are injected via `@Dependency`. Override these in tests using `withDependencies { ... }`.

**Testing framework**: Uses Swift Testing (`@Test`, `@Suite` macros), not XCTest

**Host protocol**: The daemon and the TypeScript Harness Host exchange the messages defined in `protocol/host-protocol.schema.json`. Read `protocol/README.md` for the message rules before changing it.

## Screenshots

Use `make screenshot` to check UI changes visually. It builds and launches the app, saves a PNG of the window, prints its path, and quits.

```bash
make screenshot                             # Normal launch, saved to tmp/titan.png
make screenshot SCREEN=dashboard            # Open one screen directly, saved to tmp/titan-dashboard.png
make screenshot SCREEN=dashboard OUTPUT=/tmp/a.png
```

`SCREEN` is the id of a `PreviewScreen` listed in `features/Sources/App/PreviewScreens.swift`. To add one, append an entry there that builds the view and its model. Preview screens always run on an empty in-memory database, never the real file; pass `seed` to fill it with test data. An unknown id fails and prints the available ones.

Preview screens and their test data are debug only: wrap them in `#if DEBUG`.

If the script cannot capture the window, see the permissions and exit codes at the top of `scripts/screenshot.sh`.

## Comments

Default to none. Write one only for what the code can't show: a non-obvious constraint, a workaround, or a contract callers must know. State it once, at the declaration, never again at call sites or in tests.

Rationale, rejected alternatives and history go in the commit message or PR.

Ignore the comment density of surrounding code. When changing code, delete comments that no longer earn their place.

`make lint` limits comment length and rejects bare issue references like `#90`. Fix a failure by cutting the comment. For a rare comment that needs the length, put `// lint:allow-long-comment <reason>` directly above it.

## Pull requests

Every PR to `main` needs a release label, which Release Drafter uses to group the release notes: `feature`, `enhancement`, `bug`, `fix`, `maintenance`, `dependencies`, `documentation`, or `skip-changelog` to leave it out. Add `major` as well for a breaking change.
