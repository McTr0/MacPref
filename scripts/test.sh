#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TOOLCHAIN_BIN="$(dirname "$(xcrun --find swiftc)")"
TESTING_PLUGIN="$TOOLCHAIN_BIN/../lib/swift/host/plugins/testing/libTestingMacros.dylib"
TEST_COMMAND=(swift test --package-path "$PROJECT_DIR" --scratch-path "$PROJECT_DIR/.build" --disable-sandbox)
if [ -f "$TESTING_PLUGIN" ]; then
  TEST_COMMAND+=(-Xswiftc -load-plugin-library -Xswiftc "$TESTING_PLUGIN")
fi
"${TEST_COMMAND[@]}" "$@"
