.PHONY: help check-tools build app daemon host test test-app test-core test-daemon test-host test-scripts run-daemon lint format protocol screenshot
.PHONY: coverage coverage-app coverage-core coverage-daemon coverage-host

help:
	@echo "make check-tools - check that installed tools match the pinned versions"
	@echo "make build - build the app, daemon and host"
	@echo "make app - build the Xcode app"
	@echo "make daemon - build titand and titanctl"
	@echo "make host - compile the Harness Host to host/dist/harness-host"
	@echo "make run-daemon - compile the host and run titand with TITAN_HOST_EXECUTABLE set to it"
	@echo "make test - run all tests"
	@echo "make test-app - test the features package"
	@echo "make test-core - test the core package"
	@echo "make test-daemon - compile the host and test the daemon package"
	@echo "make test-scripts - test the host protocol generator and coverage reporter"
	@echo "make test-host - compile, type check and test the host project"
	@echo "make coverage - report line coverage for all packages and the host"
	@echo "make coverage-app - test and report coverage for the features package"
	@echo "make coverage-core - test and report coverage for the core package"
	@echo "make coverage-daemon - compile the host, then test and report coverage for the daemon package"
	@echo "make coverage-host - compile, type check, test and report coverage for the host project"
	@echo "make lint - check formatting, comments and the host protocol"
	@echo "make format - fix formatting in place"
	@echo "make protocol - regenerate the host protocol types from the schema"
	@echo "make screenshot [SCREEN=id] [OUTPUT=path] - launch the app and save a PNG of its window"

check-tools:
	@./scripts/check-tools.sh

build: app daemon host

app:
	xcodebuild build \
		-project titan.xcodeproj \
		-scheme titan \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		CODE_SIGNING_ALLOWED=NO

daemon:
	cd daemon && swift build

host: check-tools
	cd host && bun install --frozen-lockfile && bun run build

run-daemon: host
	cd daemon && TITAN_HOST_EXECUTABLE="$(CURDIR)/host/dist/harness-host" swift run titand --generate-token

test: test-app test-core test-daemon test-host test-scripts

test-app:
	cd features && swift test

test-core:
	cd core && swift test

test-daemon: host
	cd daemon && swift test

test-scripts:
	./scripts/test-generate-host-protocol.py
	./scripts/test-coverage-summary.py

test-host: host
	cd host && bun run typecheck && bun test

coverage: coverage-app coverage-core coverage-daemon coverage-host

coverage-app:
	cd features && swift test --enable-code-coverage
	report="$$(cd features && swift test --show-codecov-path)" && ./scripts/coverage-summary.py --swift "Features (Swift)" features "$$report"

coverage-core:
	cd core && swift test --enable-code-coverage
	report="$$(cd core && swift test --show-codecov-path)" && ./scripts/coverage-summary.py --swift "Core (Swift)" core "$$report"

coverage-daemon: host
	cd daemon && swift test --enable-code-coverage
	report="$$(cd daemon && swift test --show-codecov-path)" && ./scripts/coverage-summary.py --swift "Daemon (Swift)" daemon "$$report"

coverage-host: host
	cd host && bun run typecheck && bun test --coverage --coverage-reporter=lcov --coverage-dir=coverage
	./scripts/coverage-summary.py --lcov "Host (TypeScript)" host/coverage/lcov.info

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
