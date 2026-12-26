#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/NotchPeek.app"
CONTENTS="$APP/Contents"
BIN="$CONTENTS/MacOS/NotchPeek"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$ROOT/NotchPeek/Info.plist" "$CONTENTS/Info.plist"
if [ -d "$ROOT/Resources" ]; then
  cp -R "$ROOT/Resources/." "$CONTENTS/Resources/"
  chmod +x "$CONTENTS/Resources/notchpeek-statusline.sh"
fi

SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(/usr/bin/find "$ROOT/NotchPeek" -name '*.swift' -print)

SDK_PATH="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"

/usr/bin/swiftc \
  -swift-version 5 \
  -target arm64-apple-macos15.0 \
  -sdk "$SDK_PATH" \
  -O \
  -o "$BIN" \
  "${SOURCES[@]}" \
  -framework AppKit \
  -framework SwiftUI \
  -framework CoreServices

/usr/bin/codesign --force --sign - "$APP"
/usr/bin/codesign --verify --strict "$APP"

echo "$APP"
