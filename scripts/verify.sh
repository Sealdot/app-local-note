#!/bin/sh
set -eu

if [ "${1:-}" = "--background" ]; then
  "$(dirname "$0")/test.sh" --background
else
  "$(dirname "$0")/test.sh"
fi
"$(dirname "$0")/package-app.sh"

plutil -lint build/LocalNote.app/Contents/Info.plist
codesign --verify --deep --strict build/LocalNote.app
for arch in arm64 x86_64; do
  xcrun lipo build/LocalNote.app/Contents/MacOS/LocalNote -verify_arch "$arch"
done

if [ ! -s "build/LocalNote.app/Contents/Resources/AppIcon.icns" ]; then
  echo "Packaged app icon is missing" >&2
  exit 1
fi

if [ "$(plutil -extract CFBundleIconFile raw build/LocalNote.app/Contents/Info.plist)" != "AppIcon" ]; then
  echo "Packaged app must reference AppIcon.icns" >&2
  exit 1
fi

if [ "$(plutil -extract LSUIElement raw build/LocalNote.app/Contents/Info.plist)" != "true" ]; then
  echo "Packaged app must be a menu bar LSUIElement" >&2
  exit 1
fi

if rg -n --hidden \
  -g '!build/**' \
  -g '!.git/**' \
  '(ntn_[A-Za-z0-9]{20,}|secret_[A-Za-z0-9]{20,}|gh[opsu]_[A-Za-z0-9]{20,})' .; then
  echo "Potential credential found in source tree" >&2
  exit 1
fi

echo "Verification passed"
