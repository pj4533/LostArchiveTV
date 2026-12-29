#!/bin/bash
# Xcode Cloud runs this after each xcodebuild. No release without the entitlement for iCloud sync, see docs/icloud_sync.md.
set -euo pipefail

# Set only when something was archived
[ -n "${CI_ARCHIVE_PATH:-}" ] || exit 0
[ "${CI_XCODEBUILD_EXIT_CODE:-0}" = 0 ] || exit 0

shopt -s nullglob
# The app as it goes to the App Store, if there is one yet. Otherwise the one in the archive.
APPS=()
if [ -n "${CI_APP_STORE_SIGNED_APP_PATH:-}" ]; then
  IPAS=("$CI_APP_STORE_SIGNED_APP_PATH"/*.ipa)
  if [ "${#IPAS[@]}" -gt 0 ]; then
    WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
    unzip -q "${IPAS[0]}" -d "$WORK"
    APPS=("$WORK"/Payload/*.app)
  fi
fi
[ "${#APPS[@]}" -gt 0 ] || APPS=("$CI_ARCHIVE_PATH"/Products/Applications/*.app)
[ "${#APPS[@]}" -gt 0 ] || { echo "No app found to check" >&2; exit 1; }
"$(dirname "$0")/../scripts/check_icloud.sh" "${APPS[0]}"
