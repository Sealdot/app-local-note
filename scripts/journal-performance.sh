#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' INT HUP TERM

sw_vers -productVersion
sysctl -n machdep.cpu.brand_string
xcrun swiftc --version
if [ "${1:-}" = "--responsiveness" ]; then
  nice -n 9 xcrun swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macos11.0" \
    -DJOURNAL_LOAD_CHECK Sources/LocalNoteCore/*.swift Sources/LocalNoteApp/[A-Z]*.swift \
    scripts/JournalPerformance.swift scripts/JournalLoad.swift -o "$work/JournalPerformance"
elif [ "${1:-}" = "--idle-window" ]; then
  # Explicit opt-in. The visible test window stays behind other applications.
  nice -n 9 xcrun swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macos11.0" \
    -DJOURNAL_IDLE_CHECK -DJOURNAL_IDLE_WINDOW Sources/LocalNoteCore/*.swift \
    Sources/LocalNoteApp/[A-Z]*.swift scripts/JournalPerformance.swift -o "$work/JournalPerformance"
elif [ "${1:-}" = "--idle" ]; then
  nice -n 10 xcrun swiftc -Onone -j 1 -DJOURNAL_IDLE_CHECK \
    Sources/LocalNoteCore/*.swift \
    Sources/LocalNoteApp/Appearance.swift \
    Sources/LocalNoteApp/AppModel.swift \
    Sources/LocalNoteApp/QuickCapture.swift \
    Sources/LocalNoteApp/JournalSession.swift \
    Sources/LocalNoteApp/DataArchiveView.swift \
    scripts/JournalPerformance.swift \
    -o "$work/JournalPerformance"
else
  nice -n 10 xcrun swiftc -O -j 1 \
    Sources/LocalNoteCore/DateKey.swift \
    Sources/LocalNoteCore/Domain.swift \
    Sources/LocalNoteCore/Journal.swift \
    Sources/LocalNoteCore/Persistence.swift \
    scripts/JournalPerformance.swift \
    -o "$work/JournalPerformance"
fi
TMPDIR="$work" nice -n 10 "$work/JournalPerformance"
