#!/usr/bin/env bash
# Compile Domain + Infra + AppCore + Adapters + Tests into a temporary binary and run (no Xcode project).
set -euo pipefail

cd "$(dirname "$0")/.."

BUILD_DIR="./build/tests"
mkdir -p "$BUILD_DIR"

SOURCES=$(find Sources/{Domain,Infra,AppCore,Adapters} -name '*.swift' | sort)
TESTS=$(find Tests -name '*.swift' | sort)

if [[ -z "$TESTS" ]]; then
  echo "error: no Tests/*.swift found" >&2
  exit 1
fi

OUT="$BUILD_DIR/DashIslandTests"

# shellcheck disable=SC2086
swiftc \
  -target "arm64-apple-macos13.0" \
  -parse-as-library \
  -O \
  -j 6 \
  -framework Combine \
  -framework Security \
  -framework ServiceManagement \
  -framework AppKit \
  -framework CoreGraphics \
  -o "$OUT" \
  $SOURCES \
  $TESTS

echo "→ running $OUT"
"$OUT"
