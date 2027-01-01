.PHONY: help build test test-lib acp-types dmg

help:
	@echo "make build - build the entire project"
	@echo "make test - run all tests"
	@echo "make test-lib - test the lib package"
	@echo "make dmg - build a Release Hercules.dmg into build/dist (ad-hoc signed unless SIGN_IDENTITY is set)"
	@echo "make acp-types - regenerate the ACP Swift types from the vendored schema (not part of build)"

build:
	xcodebuild build \
		-project Hercules.xcodeproj \
		-scheme Hercules \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		-skipPackagePluginValidation \
		CODE_SIGNING_ALLOWED=NO

test:
	xcodebuild test \
		-project Hercules.xcodeproj \
		-scheme Hercules \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		-skipPackagePluginValidation \
		-skip-testing HerculesUITests \
		CODE_SIGNING_ALLOWED=NO

test-lib:
	cd lib && swift test

dmg:
	scripts/build-dmg.sh

# Deliberate, reviewed step: see lib/Vendor/acp-schema/README.md. Never a dependency of build.
acp-types:
	python3 lib/Scripts/generate-acp-types.py
