#!/bin/sh
set -eu

"$(dirname "$0")/test.sh" --performance
"$(dirname "$0")/package-app.sh"

"$(dirname "$0")/smoke-app-isolated.sh" build/LocalNote.app
