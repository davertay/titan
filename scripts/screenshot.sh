#!/usr/bin/env bash
# Build and launch the app, then capture its main window as a PNG.
#
# Usage: screenshot.sh [screen] [output_path]
#   screen       a PreviewScreen id, opened directly with its test data.
#                Omit or pass "" to launch the app normally.
#   output_path  default: tmp/titan.png, or tmp/titan-<screen>.png
#
# Set KEEP_OPEN=1 to leave the app running after the capture.
#
# The controlling terminal needs Screen Recording permission.
#
# Exit codes:
#   1  build failed
#   2  app bundle not found
#   3  app exited early (e.g. unknown screen), or no window appeared
#   4  screencapture failed
#   5  screen is locked or the screensaver is active

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SCREEN="${1:-}"
OUTPUT="${2:-tmp/titan${SCREEN:+-$SCREEN}.png}"

fail() {
  local code="$1"
  shift
  echo "error: $*" >&2
  exit "$code"
}

if pgrep -x ScreenSaverEngine >/dev/null; then
  fail 5 "the screensaver is active; dismiss it and retry"
fi
LOCKED="$(ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers.0.CGSSessionScreenIsLocked raw - 2>/dev/null || true)"
if [ "$LOCKED" = "true" ]; then
  fail 5 "the screen is locked; unlock it and retry"
fi

WORK_DIR="$(mktemp -d)"
APP_PID=""
cleanup() {
  if [ -n "$APP_PID" ]; then
    kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "Building..."
if ! make build >"$WORK_DIR/build.log" 2>&1; then
  grep -E 'error:' "$WORK_DIR/build.log" >&2 || tail -n 40 "$WORK_DIR/build.log" >&2
  fail 1 "build failed"
fi

PRODUCTS_DIR="$(
  xcodebuild -showBuildSettings \
    -project titan.xcodeproj \
    -scheme titan \
    -destination 'platform=macOS,arch=arm64' 2>/dev/null |
    awk -F' = ' '$1 ~ /^ *BUILT_PRODUCTS_DIR$/ && !found { print $2; found = 1 }'
)"
EXECUTABLE="$PRODUCTS_DIR/titan.app/Contents/MacOS/titan"
[ -x "$EXECUTABLE" ] || fail 2 "app not found at $EXECUTABLE"

# Prints the ID of the largest normal window owned by a process, if any.
window_id() {
  osascript -l JavaScript - "$1" <<'JXA'
ObjC.import("CoreGraphics");
function run([pid]) {
  const list = $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID);
  const area = (w) => w.kCGWindowBounds.Width * w.kCGWindowBounds.Height;
  const windows = ObjC.deepUnwrap(ObjC.castRefToObject(list))
    .filter((w) => w.kCGWindowOwnerPID === Number(pid) && w.kCGWindowLayer === 0)
    .sort((a, b) => area(b) - area(a));
  return windows.length ? windows[0].kCGWindowNumber : "";
}
JXA
}

# Run the executable directly rather than through `open`, so an instance the
# user already has running is left alone and early exits are visible here.
echo "Launching${SCREEN:+ screen '$SCREEN'}..."
TITAN_SCREEN="$SCREEN" "$EXECUTABLE" -ApplePersistenceIgnoreState YES >"$WORK_DIR/app.log" 2>&1 &
APP_PID=$!

WINDOW=""
for _ in {1..60}; do
  sleep 0.25
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    cat "$WORK_DIR/app.log" >&2
    fail 3 "the app exited before showing a window"
  fi
  WINDOW="$(window_id "$APP_PID")"
  [ -z "$WINDOW" ] || break
done
if [ -z "$WINDOW" ]; then
  cat "$WORK_DIR/app.log" >&2
  fail 3 "no window appeared within 15 seconds"
fi

# Inactive windows draw their controls greyed out, so bring the app forward.
osascript -l JavaScript - "$APP_PID" >/dev/null <<'JXA' || true
ObjC.import("AppKit");
function run([pid]) {
  const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(pid));
  app.activateWithOptions($.NSApplicationActivateAllWindows | $.NSApplicationActivateIgnoringOtherApps);
}
JXA

# Let the window finish drawing and animating in.
sleep 1

mkdir -p "$(dirname "$OUTPUT")"
screencapture -x -o -t png -l "$WINDOW" "$OUTPUT" ||
  fail 4 "screencapture failed; check System Settings > Privacy & Security > Screen Recording"

if [ "${KEEP_OPEN:-0}" = "1" ]; then
  echo "Left the app running (pid $APP_PID)"
  disown "$APP_PID"
  APP_PID=""
fi

echo "Saved $OUTPUT"
