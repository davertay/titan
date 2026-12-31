# AGENTS.md

## Commands

Use the Makefile in the root folder.

```bash
make build        # Build the entire project
make test         # Run all tests
make test-scripts # Test the host protocol generator
make test-host    # Type check and test the host project
make lint         # Check formatting, comments and the host protocol
make format       # Fix formatting
make protocol     # Regenerate the host protocol types from the schema
make screenshot   # Launch the app and save a PNG of its window
```

Run `make format` before committing, and `make lint` to check.

`make test`, `make test-host`, `make lint` and `make format` need Bun: `brew install bun`.

To run a single test, use `swift test` with a filter from within the package folders:

```bash
cd core && swift test --filter CoreTests
cd core && swift test --filter "CoreTests/MyTest"
```

## Architecture

Titan is a macOS desktop app. Two SPM packages consumed by a thin Xcode app target — all
logic lives in the packages (Swift 6 language mode, targeting macOS 15+).

`titan/`    - root level wrapper
`core/`     - domain library, no UI
`features/` - main app scene and feature modules
`host/`     - TypeScript project for the Harness Host, run with Bun
`protocol/` - JSON Schema and example messages for the host protocol

## Key Patterns

**Standalone modules**: One module per major feature in `features/`. A parent feature may import a child feature it composes, one way only (`WorkflowDashboard` imports `WorkflowCard`). Sibling features never import each other, and `App` does the top-level wiring. `PreviewHarness` is not a feature: it holds the support code for `make screenshot`.

**Dependency injection via [swift-dependencies](https://github.com/pointfreeco/swift-dependencies)**: Calendar, current date (`date.now`), and UUID generation are injected via `@Dependency`. Override these in tests using `withDependencies { ... }`.

**Testing framework**: Uses Swift Testing (`@Test`, `@Suite` macros), not XCTest

## Host protocol

The daemon and the TypeScript Harness Host exchange the messages defined in `protocol/host-protocol.schema.json`. Read `protocol/README.md` for the message rules before changing it.

After changing the schema, run `make protocol` and commit the result. It runs `scripts/generate-host-protocol.py`, which writes `core/Sources/HostProtocol/Generated/HostProtocol.swift` and `host/src/generated/host-protocol.ts`. Never edit those files by hand. The rest of the `HostProtocol` library in `core/` is handwritten, and so are the decoding helpers in `host/src/json-coding.ts` that the generated TypeScript imports.

Give every new message, command and event type an example in `protocol/examples/known/`. The Swift and TypeScript tests pick up new files automatically.

`make lint` fails if a generated file is out of date or a type has no known example. The check changes no files.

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
