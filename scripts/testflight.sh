#!/bin/bash
# Unattended TestFlight release. Builds committed HEAD in a temp copy; never touches the checkout.
#   scripts/testflight.sh             archive + export only (no upload)
#   scripts/testflight.sh --upload    archive + export + upload to TestFlight
# Needs an App Store Connect team key (Admin) configured in $CONF, and the five API values in the
# gitignored LostArchiveTV-Dev scheme. Uses only Apple tools, and scripts/packager/build.sh, which loads
# source code and build tools with fixed checksums. Never prints secret values.
set -euo pipefail
set +x; umask 077

SCHEME=LostArchiveTV
TEAM_ID=U3FNBSFU75
CONF="${LATV_RELEASE_CONF:-$HOME/.config/lostarchivetv/release.env}"   # ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY_PATH
UPLOAD=0
case "${1:-}" in "") ;; --upload) UPLOAD=1 ;; *) echo "usage: $0 [--upload]" >&2; exit 2 ;; esac

REPO="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
SECRETS_SCHEME="${LATV_SECRETS_SCHEME:-$REPO/LostArchiveTV.xcodeproj/xcuserdata/$USER.xcuserdatad/xcschemes/LostArchiveTV-Dev.xcscheme}"
[ -z "$(git -C "$REPO" status --porcelain)" ] || { echo "Commit your changes first: this builds HEAD." >&2; exit 1; }
[ -f "$SECRETS_SCHEME" ] || { echo "Missing dev scheme with keys: $SECRETS_SCHEME" >&2; exit 1; }
[ -f "$CONF" ] || { echo "Missing release config: $CONF" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF"
: "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_PRIVATE_KEY_PATH:?}"
[ -r "$ASC_PRIVATE_KEY_PATH" ] || { echo "Cannot read the App Store Connect key" >&2; exit 1; }
export ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY_PATH
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_PRIVATE_KEY_PATH"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
# Exported values would be substituted into Info.plist's $(OPENAI_API_KEY) etc.
unset OPENAI_API_KEY PINECONE_API_KEY PINECONE_HOST ARCHIVE_COOKIE MIXPANEL_TOKEN

WORK="$(mktemp -d "${TMPDIR:-/tmp}/latv-release.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT           # source copy, Secrets, derived data, archive
OUT="${LATV_OUT:-$HOME/Library/Logs/LostArchiveTV-release/$(date +%Y%m%d-%H%M%S)}"; mkdir -p "$OUT"
mkdir "$WORK/src"
git -C "$REPO" archive HEAD | tar -x -C "$WORK/src"

# The library with FFmpeg is not in git. It is built from HEAD's recipe; finished parts are kept in the checkout's
# .build folder, so only the first release takes the few minutes. Without it there is no release.
echo "Building the packager library"
PACKAGER_WORK="${PACKAGER_WORK:-$REPO/.build/packager}" "$WORK/src/scripts/packager/build.sh" \
  || { echo "No release without Packager.xcframework." >&2; exit 1; }

# Fill the placeholders in the temp copy of SecretsTemplate.swift itself: one Secrets struct, no collision.
/usr/bin/python3 -I - "$SECRETS_SCHEME" "$WORK/src/LostArchiveTV/SecretsTemplate.swift" <<'PY'
import sys, xml.etree.ElementTree as ET
scheme, target = sys.argv[1:]
need = ["OPENAI_API_KEY", "PINECONE_API_KEY", "PINECONE_HOST", "ARCHIVE_COOKIE", "MIXPANEL_TOKEN"]
vals = {e.get("key"): e.get("value") or "" for e in ET.parse(scheme).getroot().iter("EnvironmentVariable")
        if e.get("isEnabled") == "YES"}
missing = [k for k in need if not vals.get(k)]
if missing: sys.exit("missing or empty in dev scheme: " + ", ".join(missing))
text = open(target).read()
for k in need:
    v = vals[k]
    if any(ord(c) < 32 for c in v): sys.exit("control character in " + k)
    ph = "${" + k + "}"
    if text.count(ph) != 1: sys.exit("template placeholder problem: " + k)
    text = text.replace(ph, v.replace("\\", "\\\\").replace('"', '\\"'))
open(target, "w").write(text)
print("Secrets generated (values not shown)")
PY

BUILD="$(/usr/bin/python3 -I "$REPO/scripts/asc_build_number.py")"
echo "Building HEAD $(git -C "$REPO" rev-parse --short HEAD), build number: $BUILD"

xcodebuild archive -project "$WORK/src/LostArchiveTV.xcodeproj" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$WORK/dd" -archivePath "$WORK/LATV.xcarchive" \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PACKAGER_REQUIRED' \
  CURRENT_PROJECT_VERSION="$BUILD" "${AUTH[@]}" >"$OUT/archive.log" 2>&1 \
  || { grep -E 'error:|FAILED' "$OUT/archive.log" >&2; echo "Log: $OUT/archive.log" >&2; exit 1; }

# FFmpeg and dav1d may only be given on together with their licences. The app shows them in its settings.
NOTICE="$(echo "$WORK"/LATV.xcarchive/Products/Applications/*.app/NOTICE.md)"
cmp -s "$WORK/src/LostArchiveTV/NOTICE.md" "$NOTICE" \
  || { echo "The app has no NOTICE.md, or another one. No release without the licences of FFmpeg and dav1d." >&2; exit 1; }

cat >"$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>export</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$WORK/LATV.xcarchive" -exportPath "$WORK/export" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" "${AUTH[@]}" >"$OUT/export.log" 2>&1 \
  || { grep -E 'error:|FAILED' "$OUT/export.log" >&2; echo "Log: $OUT/export.log" >&2; exit 1; }

[ -d "$WORK/LATV.xcarchive/dSYMs" ] && cp -R "$WORK/LATV.xcarchive/dSYMs" "$OUT/"
shopt -s nullglob; IPAS=("$WORK"/export/*.ipa)
[ "${#IPAS[@]}" -eq 1 ] || { echo "expected one IPA, got ${#IPAS[@]}" >&2; exit 1; }

# Without the entitlement the app would run and never sync. The signature in the package is the one that counts.
mkdir "$WORK/ipa"; unzip -q "${IPAS[0]}" -d "$WORK/ipa"
"$REPO/scripts/check_icloud.sh" "$WORK"/ipa/Payload/*.app || { echo "Not uploaded." >&2; exit 1; }

if [ "$UPLOAD" -eq 0 ]; then
  cp "${IPAS[0]}" "$OUT/"; echo "Export OK, not uploaded: $OUT"; exit 0
fi
xcrun altool --upload-package "${IPAS[0]}" --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID" \
  --p8-file-path "$ASC_PRIVATE_KEY_PATH" --wait 2>&1 | tee "$OUT/upload.log"
echo "Uploaded build $BUILD. The Internal TestFlight group receives every build automatically."
