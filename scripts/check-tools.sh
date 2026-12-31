#!/usr/bin/env bash
# Checks that the installed tools match the versions this repo pins.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

failed=0

# check <tool> <pinned version> <file that pins it>
check() {
  local tool="$1" want="$2" source="$3" have
  if [ -z "$want" ]; then
    echo "error: no $tool version found in $source" >&2
    failed=1
  elif ! command -v "$tool" >/dev/null; then
    echo "error: $tool is not installed, need $want (pinned in $source)" >&2
    failed=1
  else
    have="$("$tool" --version)"
    if [ "$have" != "$want" ]; then
      echo "error: $tool is $have, need $want (pinned in $source)" >&2
      failed=1
    fi
  fi
}

bun_version="$(sed -nE 's/.*"packageManager": *"bun@([^"+]+).*/\1/p' host/package.json)"
check bun "$bun_version" host/package.json

exit "$failed"
