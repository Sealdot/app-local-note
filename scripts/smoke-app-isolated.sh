#!/bin/sh
# Launch an unchanged packaged binary without accessing local notes or Notion.
set -eu

app="${1:-build/LocalNote.app}"
app="$(cd "$app" && pwd)"
mkdir -p build
isolation="$(mktemp -d "$PWD/build/isolated-launch.XXXXXX")"
mkdir -p "$isolation/home/Library/Application Support/LocalNote/days" "$isolation/home/Library/Application Support/LocalNote/sync" "$isolation/tmp"
cat > "$isolation/isolation.sb" <<'PROFILE'
(version 1)
(allow default)
(deny network*)
(deny mach-lookup (global-name-regex #"^com\.apple\.(security|Security|secd)"))
(deny file-read* file-write* (subpath (param "REAL_DATA")))
(deny file-read* file-write* (subpath (param "REAL_KEYCHAINS")))
(deny file-read* file-write* (literal (param "REAL_PREFS")))
PROFILE

CFFIXED_USER_HOME="$isolation/home" TMPDIR="$isolation/tmp/" \
  /usr/bin/sandbox-exec -f "$isolation/isolation.sb" \
  -D "REAL_DATA=$HOME/Library/Application Support/LocalNote" \
  -D "REAL_KEYCHAINS=$HOME/Library/Keychains" \
  -D "REAL_PREFS=$HOME/Library/Preferences/dev.sealdot.LocalNote.plist" \
  "$app/Contents/MacOS/LocalNote" --background -notionPageID '' \
  > "$isolation/stdout.log" 2> "$isolation/stderr.log" &
pid=$!
cleanup() {
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
sleep 3
kill -0 "$pid"

first_rss=""
maximum_rss=0
last_cpu="0.0"
sample=1
while [ "$sample" -le 8 ]; do
  rss_kb="$(ps -o rss= -p "$pid" | tr -d ' ')"
  last_cpu="$(ps -o %cpu= -p "$pid" | tr -d ' ')"
  test -n "$rss_kb"
  if [ -z "$first_rss" ]; then first_rss="$rss_kb"; fi
  if [ "$rss_kb" -gt "$maximum_rss" ]; then maximum_rss="$rss_kb"; fi
  sleep 3
  sample=$((sample + 1))
done
kill -0 "$pid"
growth_kb=$((maximum_rss - first_rss))
echo "Isolated app: $app"
echo "Isolation evidence: $isolation"
echo "Idle samples: first=${first_rss}KB max=${maximum_rss}KB growth=${growth_kb}KB finalCPU=${last_cpu}%"
if [ "$maximum_rss" -gt 131072 ]; then
  echo "RSS exceeded 128MB smoke-test ceiling" >&2
  exit 1
fi
if [ "$growth_kb" -gt 16384 ]; then
  echo "Idle RSS grew by more than 16MB during the sample" >&2
  exit 1
fi
echo "Isolated startup and idle smoke passed"
