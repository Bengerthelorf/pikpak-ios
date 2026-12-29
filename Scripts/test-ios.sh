#!/bin/bash
# Run on a Mac with the full Xcode toolchain and an iOS 18+ simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-all}"
case "$mode" in
    all|--visual|--motion|--launch) ;;
    -h|--help)
        echo 'Run bash Scripts/test-ios.sh for all checks or append --visual for the native UI comparison.'
        echo 'Use --motion to capture a movie of two UI tests in a fresh, temporary simulator.'
        echo 'Use --launch to check seven independent sample launches and save screenshots.'
        echo 'Set DEVICE_FAMILY=iPad to select a tablet. DESTINATION applies only to all and --visual.'
        exit 0
        ;;
    *) echo "Unknown option $mode. Use --help." >&2; exit 2 ;;
esac
if ! command -v xcodebuild >/dev/null || ! xcrun --find simctl >/dev/null; then
    echo "Xcode and its Simulator tools are required. Select the correct Xcode in Settings > Locations." >&2
    exit 2
fi
if [[ "$mode" == --motion ]]; then
    exec python3 Scripts/record-motion.py --family "${DEVICE_FAMILY:-iPhone}"
fi
if [[ "$mode" == --launch ]]; then
    exec python3 Scripts/record-motion.py --launch --family "${DEVICE_FAMILY:-iPhone}"
fi
xcodebuild -version
python3 Scripts/verify-project.py
if [[ "$mode" == all ]]; then
    swift test
    bash Scripts/check-extensions.sh
fi

# An explicit destination string also covers CI that provisions its own device.
if [[ -z "${DESTINATION:-}" ]]; then
    selected="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
kind = sys.argv[1]
devices = []
for runtime, rows in json.load(sys.stdin)["devices"].items():
    version = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not version or int(version[1]) < 18:
        continue
    for row in rows:
        if row.get("isAvailable", True) and row["name"].startswith(kind):
            devices.append(((int(version[1]), int(version[2])), row.get("state") == "Booted", row["name"], row["udid"]))
if not devices:
    sys.exit(f"Add an iOS 18 or newer {kind} simulator in Xcode, or specify DESTINATION.")
print(max(devices)[3])
' "${DEVICE_FAMILY:-iPhone}")"
    DESTINATION="platform=iOS Simulator,id=$selected"
fi

echo "Testing PikPak on $DESTINATION"
project=(-project PikPak.xcodeproj -scheme PikPak -configuration Debug -derivedDataPath "$PWD/build/DerivedData")
results="$PWD/build/Acceptance/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$results"
# Keep a local copy of the native app's UI test attachments even when a
# subsequent assertion or device build fails. Always retain the original logs.
bundle="$results/PikPak.xcresult"
echo "Saving Simulator results in $bundle"
export_screens() {
    if [[ -d "$bundle" ]] && xcrun xcresulttool help export attachments >/dev/null 2>&1; then
        xcrun xcresulttool export attachments --path "$bundle" --output-path "$results/Attachments" ||
            echo "Open $bundle in Xcode to inspect UI test attachments." >&2
    fi
}
trap export_screens EXIT
testing=(test)
if [[ "$mode" == --visual ]]; then
    # These tests attach the Apple SDK's own screenshots to the result bundle.
    cases=(
        testTabSelectionAndSeasonSurviveRoundTrip
        testPrimaryPlayFollowsTheSelectedSeason
        testRealAVKitSessionAndExtendedControlsWithoutLogin
        testVideoOutputAndSettingsTab
        testEditDescriptionThenReturnToTheSameSeason
        testTransferDetailsOpenTheCompletedDownload
        testSettingsSearchGoesDirectlyToVideoControls
        testDebugSampleStartsInSeasonTwoWithTheRegularTabBar
        testContinueWatchingKeepsLibraryAndDriveHistorySeparate
        testSeasonTwoCanStartInLandscapeWithoutScrolling
    )
    for test_case in "${cases[@]}"; do
        testing+=("-only-testing:PikPakUITests/PikPakUITests/$test_case")
    done
fi
xcodebuild "${project[@]}" -destination "$DESTINATION" -parallel-testing-enabled NO \
    -resultBundlePath "$bundle" "${testing[@]}"
if [[ "$mode" == --visual ]]; then exit 0; fi
# Compile release-only branches for real iOS devices without installing or signing.
xcodebuild -project PikPak.xcodeproj -scheme PikPak -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$PWD/build/DerivedData" \
    CODE_SIGNING_ALLOWED=NO build
