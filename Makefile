.PHONY: help build test test-core test-features lint format screenshot

help:
	@echo "make build - build the entire project"
	@echo "make test - run all tests"
	@echo "make test-core - test the core package"
	@echo "make test-features - test the features package"
	@echo "make lint - check formatting and comments"
	@echo "make format - fix formatting in place"
	@echo "make screenshot [SCREEN=id] [OUTPUT=path] - launch the app and save a PNG of its window"

build:
	xcodebuild build \
		-project titan.xcodeproj \
		-scheme titan \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		CODE_SIGNING_ALLOWED=NO

test: test-core test-features

test-core:
	cd core && swift test

test-features:
	cd features && swift test

lint:
	./scripts/lint.sh lint
	./scripts/lint-comments.py

format:
	./scripts/lint.sh format

screenshot:
	./scripts/screenshot.sh "$(SCREEN)" "$(OUTPUT)"
