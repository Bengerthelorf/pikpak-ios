#!/bin/bash
# Run on a Mac with the full Xcode toolchain and an iOS 18+ simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v xcodebuild >/dev/null || ! xcrun --find simctl >/dev/null; then
    echo 'Select the full Xcode toolchain to run iOS tests.' >&2
    exit 2
fi
python3 Scripts/verify-project.py
swift test
bash Scripts/check-extensions.sh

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
xcodebuild "${project[@]}" -destination "$DESTINATION" -parallel-testing-enabled NO \
    -resultBundlePath "$results/PikPak.xcresult" test
# Compile release-only branches for real iOS devices without installing or signing.
xcodebuild -project PikPak.xcodeproj -scheme PikPak -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$PWD/build/DerivedData" \
    CODE_SIGNING_ALLOWED=NO build
