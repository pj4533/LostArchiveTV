#!/bin/bash
# Fails when a signed app may not use iCloud. Such an app builds and runs, but never syncs, and nothing says so.
#   scripts/check_icloud.sh <path to LATV.app>
set -euo pipefail
KEY=com.apple.developer.ubiquity-kvstore-identifier
WANTED=U3FNBSFU75.com.saygoodnight.LostArchiveTV
FILE="$(mktemp)"; trap 'rm -f "$FILE"' EXIT
codesign -d --entitlements - --xml "$1" >"$FILE" 2>/dev/null || { echo "Cannot read the signature of $1" >&2; exit 1; }
# The name has dots, which plutil takes for a path unless they are escaped
FOUND="$(plutil -extract "${KEY//./\\.}" raw -o - "$FILE" 2>/dev/null || true)"
[ "$FOUND" = "$WANTED" ] || { echo "The app is signed without iCloud: $KEY is '$FOUND', not '$WANTED'" >&2; exit 1; }
echo "Signed for iCloud sync"
