.PHONY: help build test test-core test-features

help:
	@echo "make build - build the entire project"
	@echo "make test - run all tests"
	@echo "make test-core - test the core package"
	@echo "make test-features - test the features package"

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

