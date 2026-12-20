#!/bin/bash
# Build first with scripts/build.sh. Package the verified app into a drag-install disk image.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist")"
APP="$ROOT/../KongFolio.app"
OUTPUT="${1:-$ROOT/../KongFolio-$VERSION-arm64.dmg}"
codesign --verify --deep --strict "$APP"
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/kongfolio-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
ditto --norsrc --noextattr "$APP" "$STAGING/KongFolio.app"
ln -s /Applications "$STAGING/Applications"
for attempt in 1 2 3; do
    if result="$(hdiutil create -volname "KongFolio $VERSION" -srcfolder "$STAGING" -format UDZO -ov "$OUTPUT" 2>&1)"; then
        printf '%s\n' "$result"
        break
    else
        status=$?
        printf '%s\n' "$result" >&2
        if [[ "$result" != *"Resource busy"* || "$attempt" == 3 ]]; then exit "$status"; fi
        sleep "$((attempt * 5))"
    fi
done
hdiutil verify "$OUTPUT"
shasum -a 256 "$OUTPUT" > "$OUTPUT.sha256"
printf 'Created and verified: %s\n' "$OUTPUT"
