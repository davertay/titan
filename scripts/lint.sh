#!/usr/bin/env bash

set -uo pipefail

SWIFT_FORMAT_CFG=".swift-format"

# Directory names pruned wherever they appear in the tree. `swift format` has no
# exclude flag, and its --recursive descends into everything under a directory,
# so the exclusions have to be applied while enumerating the files instead.
EXCLUDE_DIRS=(.build build .git .swiftpm DerivedData .derivedData Generated archive)

if [ "${1:-}" = "lint" ] || [ "${1:-}" = "format" ]; then
  COMMAND="$1"
  shift
else
  echo "Usage: $(basename "$0") [lint|format] [paths ...]"
  exit 1
fi

if [ "$COMMAND" = "lint" ]; then
  EXTRA_ARGS=(--strict)
fi
if [ "$COMMAND" = "format" ]; then
  EXTRA_ARGS=(--in-place)
fi

if [ $# -eq 0 ]; then
  ROOTS=(.)
else
  ROOTS=("$@")
fi

# Assemble the prune expression: \( -false -o -name .build -o -name Generated ... \)
PRUNE=(-false)
for dir in "${EXCLUDE_DIRS[@]}"; do
  PRUNE+=(-o -name "$dir")
done

# Collect the surviving Swift files, NUL-delimited so paths with spaces survive.
FILES=()
while IFS= read -r -d '' file; do
  FILES+=("$file")
done < <(find "${ROOTS[@]}" \( "${PRUNE[@]}" \) -prune -o -type f -name '*.swift' -print0 | sort -z)

if [ ${#FILES[@]} -eq 0 ]; then
  echo "$(basename "$0"): no Swift files found under: ${ROOTS[*]}"
  exit 1
fi

swift format \
  "$COMMAND" \
  --configuration "${SWIFT_FORMAT_CFG}" \
  --parallel \
  "${EXTRA_ARGS[@]}" \
  "${FILES[@]}"
