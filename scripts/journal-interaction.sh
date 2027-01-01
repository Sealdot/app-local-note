#!/bin/sh
# Build the exact previous release and current tree against the same offscreen driver.
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' INT HUP TERM
mkdir -p "$work/old" "$work/new"
git archive v0.3.0 Sources | tar -xf - -C "$work/old"
driver="$PWD/scripts/JournalInteraction.swift"
compile_layout_driver() {
  xcrun swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macos11.0" \
    -module-name LayoutChecks Sources/LocalNoteCore/*.swift Sources/LocalNoteApp/[A-Z]*.swift "$driver" "$@"
}
(cd "$work/old" && compile_layout_driver -o check)
compile_layout_driver -D JOURNAL_CANDIDATE -o "$work/new/check"
python3 - "$work" <<'PY'
import math, pathlib, statistics, subprocess, sys
root = pathlib.Path(sys.argv[1])
paths = (root / "old", root / "new")
def boot(path):
    p = subprocess.Popen([str(path / "check"), str(path)], text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    assert p.stdout.readline().strip() == "ready"
    return p
apps = [boot(path) for path in paths]
samples = [[], []]
different = []
try:
    for name in ["today", "history", "long", "empty"]:
        a, b = [(path / (name + ".png")).read_bytes() for path in paths]
        print(name, "identical" if a == b else "DIFFERENT")
        if a != b:
            different.append(name)
    for i in range(-3, 30):
        for k in ([0, 1] if i % 2 else [1, 0]):
            p = apps[k]
            p.stdin.write("run\n")
            p.stdin.flush()
            row = list(map(float, p.stdout.readline().split()))
            assert len(row) == (2, 4)[k]
            if i >= 0:
                samples[k].append(row)
    for name, group in zip(["v0.3.0", "candidate"], samples):
        for action, times in zip(["mount", "toggle", "week", "search"], zip(*group)):
            print(name, action, "P50/P95 ms %.3f / %.3f" % (statistics.median(times), sorted(times)[math.ceil(0.95 * len(times))-1]))
finally:
    for p in apps:
        p.stdin.close()
        p.wait()
if different:
    raise SystemExit("Check daily layout in " + ", ".join(different))
PY
