#!/usr/bin/env bash
# Builds and runs the tests against a temporary home folder.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/notchpeek-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/bin"
SRC="$ROOT/NotchPeek"

# The installer looks for the helper next to the running binary.
cp "$ROOT/Resources/notchpeek-statusline.sh" "$TMP/bin/"
SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(/usr/bin/find "$SRC" -name '*.swift' ! -name NotchPeekApp.swift -print)
swiftc -swift-version 5 -o "$TMP/bin/tests" "$ROOT/Tests/main.swift" "${SOURCES[@]}"

# A stand-in process named "claude" for the scanner to find.
printf 'import Foundation\nThread.sleep(forTimeInterval: 30)\n' > "$TMP/fake.swift"
swiftc -o "$TMP/bin/claude" "$TMP/fake.swift"

HOME="$TMP/home" CFFIXED_USER_HOME="$TMP/home" "$TMP/bin/tests" "$TMP/bin/claude"
