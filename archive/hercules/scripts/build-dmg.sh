#!/bin/bash
#
# Builds Hercules.app in the Release configuration and packages it as a DMG.
# Used by `make dmg` and by .github/workflows/publish.yml.
#
# Environment:
#   SIGN_IDENTITY     codesign identity. Default "-" (ad-hoc), which runs
#                     locally but is blocked by Gatekeeper once downloaded.
#                     Use "Developer ID Application" for distribution.
#   NOTARY_KEY_PATH   App Store Connect API key (.p8). When set, the DMG is
#   NOTARY_KEY_ID     notarized and stapled; needs a Developer ID identity and
#   NOTARY_ISSUER_ID  all three variables.
#   VERSION           marketing version, e.g. 1.2.3. Default: the most recent
#                     X.Y.Z release tag in HEAD's history.
#   BUILD_NUMBER      build number. Default: HEAD's commit count.
#   OUTPUT_DIR        where Hercules.dmg lands. Default build/dist.
#
set -euo pipefail

cd "$(dirname "$0")/.."

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUTPUT_DIR="${OUTPUT_DIR:-build/dist}"
DERIVED_DATA="build/DerivedData"
APP="$DERIVED_DATA/Build/Products/Release/Hercules.app"
DMG="$OUTPUT_DIR/Hercules.dmg"

if [ -n "${NOTARY_KEY_PATH:-}" ]; then
  if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "error: notarization needs a Developer ID SIGN_IDENTITY, not ad-hoc" >&2
    exit 1
  fi
  : "${NOTARY_KEY_ID:?NOTARY_KEY_ID is required with NOTARY_KEY_PATH}"
  : "${NOTARY_ISSUER_ID:?NOTARY_ISSUER_ID is required with NOTARY_KEY_PATH}"
fi

settings=(
  CODE_SIGN_STYLE=Manual
  "CODE_SIGN_IDENTITY=$SIGN_IDENTITY"
  # Xcode injects get-task-allow into non-archive builds; notarization rejects it.
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
)
if [ "$SIGN_IDENTITY" != "-" ]; then
  settings+=("OTHER_CODE_SIGN_FLAGS=--timestamp")
fi

if [ -z "${VERSION:-}" ]; then
  VERSION="$(git describe --tags --abbrev=0 --match '[0-9]*.[0-9]*.[0-9]*' 2>/dev/null || true)"
fi
if [ -z "${BUILD_NUMBER:-}" ] && [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = false ]; then
  BUILD_NUMBER="$(git rev-list --count HEAD)"
fi
if [ -n "${VERSION:-}" ]; then
  if ! [[ "$VERSION" =~ ^[0-9A-Za-z.+-]+$ ]]; then
    echo "error: VERSION '$VERSION' is not a version string" >&2
    exit 1
  fi
  sed -i '' "s/MARKETING_VERSION = [^;]*;/MARKETING_VERSION = \"$VERSION\";/" Hercules.xcodeproj/project.pbxproj
fi
if [ -n "${BUILD_NUMBER:-}" ]; then
  agvtool new-version -all "$BUILD_NUMBER" >/dev/null
fi

echo "==> Building Hercules.app ${VERSION:-checked-in version} (${BUILD_NUMBER:-checked-in build}) (identity: $SIGN_IDENTITY)"
xcodebuild build \
  -project Hercules.xcodeproj \
  -scheme Hercules \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED_DATA" \
  -skipMacroValidation \
  -skipPackagePluginValidation \
  "${settings[@]}"

codesign --verify --deep --strict "$APP"

echo "==> Packaging $DMG"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R "$APP" "$stage/"
ln -s /Applications "$stage/Applications"
mkdir -p "$OUTPUT_DIR"
rm -f "$DMG"
hdiutil create -volname Hercules -srcfolder "$stage" -format UDZO -ov "$DMG" >/dev/null

if [ "$SIGN_IDENTITY" != "-" ]; then
  codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"
fi

if [ -n "${NOTARY_KEY_PATH:-}" ]; then
  echo "==> Notarizing"
  xcrun notarytool submit "$DMG" \
    --key "$NOTARY_KEY_PATH" \
    --key-id "$NOTARY_KEY_ID" \
    --issuer "$NOTARY_ISSUER_ID" \
    --wait
  # Fails if the submission above was not accepted.
  xcrun stapler staple "$DMG"
fi

echo "==> Done: $DMG"
