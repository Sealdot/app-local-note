#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out="${1:-build/journal-previews}"
mkdir -p "$out"
xcrun swiftc -Onone -whole-module-optimization -target "$(uname -m)-apple-macos11.0" \
  -module-name JournalPreview Sources/LocalNoteCore/*.swift \
  Sources/LocalNoteApp/[A-Z]*.swift scripts/JournalPreview.swift \
  -o "$out/JournalPreview"
if [ "$#" -gt 0 ]; then shift; fi
"$out/JournalPreview" "$out" "$@"
