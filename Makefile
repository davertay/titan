.PHONY: help check check-all check-tools build build-host test test-core test-daemon test-features test-scripts test-host lint format protocol screenshot

help:
	@echo "make check - run the quick checks: lint, scripts and host"
	@echo "make check-all - run every check, including the Swift tests and app build"
	@echo "make check-tools - check that installed tools match the pinned versions"
	@echo "make build - build the Xcode app"
	@echo "make build-host - compile the Harness Host to host/dist/harness-host"
	@echo "make test - run all tests"
	@echo "make test-core - test the core package"
	@echo "make test-daemon - test the daemon package"
	@echo "make test-features - test the features package"
	@echo "make test-scripts - test the host protocol generator"
	@echo "make test-host - compile, type check and test the host project"
	@echo "make lint - check formatting, comments and the host protocol"
	@echo "make format - fix formatting in place"
	@echo "make protocol - regenerate the host protocol types from the schema"
	@echo "make screenshot [SCREEN=id] [OUTPUT=path] - launch the app and save a PNG of its window"

check: lint test-scripts test-host

check-all: check test-core test-daemon test-features build

check-tools:
	@./scripts/check-tools.sh

build:
	xcodebuild build \
		-project titan.xcodeproj \
		-scheme titan \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		CODE_SIGNING_ALLOWED=NO

build-host: check-tools
	cd host && bun install --frozen-lockfile && bun run build

test: test-core test-daemon test-features test-scripts test-host

test-core:
	cd core && swift test

test-daemon:
	cd daemon && swift test

test-features:
	cd features && swift test

test-scripts:
	./scripts/test-generate-host-protocol.py

test-host: build-host
	cd host && bun run typecheck && bun test

lint: check-tools
	./scripts/lint.sh lint
	./scripts/lint-comments.py
	./scripts/generate-host-protocol.py --check
	cd host && bun install --frozen-lockfile && bun run lint

format: check-tools
	./scripts/lint.sh format
	cd host && bun install --frozen-lockfile && bun run format

protocol:
	./scripts/generate-host-protocol.py

screenshot:
	./scripts/screenshot.sh "$(SCREEN)" "$(OUTPUT)"
