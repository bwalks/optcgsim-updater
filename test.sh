#!/bin/bash
# Builds and runs the test suite in Tests/ against the app code in Sources/ (everything but main.swift).
set -euo pipefail
cd "$(dirname "$0")"
# Fall back to the Command Line Tools if the selected Xcode's compiler is broken.
if ! swiftc --version >/dev/null 2>&1 && [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
ROOT="$(mktemp -d /private/tmp/optcg-tests.XXXXXX)"
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin"
SRCS=()
for f in Sources/*.swift; do [[ "$f" == Sources/main.swift ]] || SRCS+=("$f"); done
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -o "$ROOT/bin/OPTCGSimTests" "${SRCS[@]}" Tests/main.swift
# The updater's own folder gets a space, like the real ~/Library/Application Support.
OPTCG_TEST_ROOT="$ROOT" \
OPTCG_SUPPORT_DIR="$ROOT/Application Support/OPTCGSimUpdater" \
OPTCG_CACHES_DIR="$ROOT/Caches" \
  "$ROOT/bin/OPTCGSimTests"
