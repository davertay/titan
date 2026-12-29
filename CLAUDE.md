# CLAUDE.md

## Commands

Use the Makefile in the root folder.

```bash
make build        # Build the entire project
make test         # Run all tests
make lint         # Check formatting
make format       # Fix formatting
```

Run `make format` before committing, and `make lint` to check.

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

## Key Patterns

**Standalone modules**: One module per major feature in `features/`. Feature modules do not import each other — only App wires them together.

**Dependency injection via [swift-dependencies](https://github.com/pointfreeco/swift-dependencies)**: Calendar, current date (`date.now`), and UUID generation are injected via `@Dependency`. Override these in tests using `withDependencies { ... }`.

**Testing framework**: Uses Swift Testing (`@Test`, `@Suite` macros), not XCTest

## Pull requests

Every PR to `main` needs a release label, which Release Drafter uses to group the release notes: `feature`, `enhancement`, `bug`, `fix`, `maintenance`, `dependencies`, `documentation`, or `skip-changelog` to leave it out. Add `major` as well for a breaking change.
