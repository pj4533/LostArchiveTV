#!/bin/bash
# Runs the tests of the sync core on the Mac, in seconds and without a simulator.
#   scripts/synccore-check.sh [arguments of swift test]
#   SYNC_RUNS=1000 scripts/synccore-check.sh --filter SyncSimulationTests    more random runs
# It makes a Swift package of links to the real files in a temporary folder. The same tests also run with all others.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${SYNC_CHECK_DIR:-$(mktemp -d)}"
[ -n "${SYNC_CHECK_DIR:-}" ] || trap 'rm -rf "$WORK"' EXIT
rm -rf "$WORK/Sources" "$WORK/Tests"
mkdir -p "$WORK/Sources/LATV" "$WORK/Tests/LATVTests"

cat > "$WORK/Package.swift" <<'PACKAGE'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "SyncCore", platforms: [.macOS(.v15)],
    targets: [.target(name: "LATV"), .testTarget(name: "LATVTests", dependencies: ["LATV"])],
    swiftLanguageModes: [.v5]
)
PACKAGE

APP="$REPO/LostArchiveTV"
ln -s "$APP"/Models/{FeedPreset,UserSelectedIdentifier,ArchiveIdentifier,StoredFavorite}.swift \
      "$APP"/Services/Sync/{SyncStamp,SyncState,SyncLists,SyncPage,SyncStart,SyncCycle,SyncFiles,CloudStore}.swift \
      "$(find "$APP" -name SavedList.swift)" "$WORK/Sources/LATV/"
TESTS="$REPO/LostArchiveTVTests"
ln -s "$TESTS"/Sync/Sync{Samples,StateTests,PageTests,StartTests,CycleTests,Simulation,SimulationTests,FilesTests}.swift \
      "$TESTS/Helpers/FakeCloud.swift" "$WORK/Tests/LATVTests/"

# More than in the app, where other tests need the main thread too
export SYNC_RUNS="${SYNC_RUNS:-6}"
cd "$WORK"
swift test "$@"
