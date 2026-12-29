#!/bin/bash
# Build with Apple's device SDK. Never supply or request signing credentials.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" = --help ]]; then
    echo "Usage: bash Scripts/build-ipa.sh"
    echo "Requires Xcode 26 or later and the Metal toolchain."
    echo "Produces build/Unsigned/PikPak-unsigned.ipa and its SHA-256 file."
    exit 0
fi
if [[ $# -ne 0 ]]; then echo "Unknown option. Try --help." >&2; exit 2; fi
if ! command -v xcodebuild >/dev/null || ! command -v xcrun >/dev/null; then
    echo "A Mac with full Xcode and the iPhoneOS SDK is required to build this IPA." >&2
    exit 2
fi
xcodebuild -version
sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
if [[ "${sdk%%.*}" -lt 26 ]]; then
    echo "Select Xcode 26 or later for the native Liquid Glass build." >&2
    exit 2
fi
if ! xcrun --sdk iphoneos metal --version >/dev/null 2>&1; then
    echo "Install the Metal Toolchain in Xcode Components or run xcodebuild -downloadComponent MetalToolchain." >&2
    exit 2
fi

python3 Scripts/verify-project.py
out="$PWD/build/Unsigned"
derived="$PWD/build/UnsignedDerivedData"
mkdir -p "$out"
echo "Building PikPak for iOS devices using iPhoneOS $sdk"
# Limit simultaneous compiler jobs on shared macOS hosts. Local builds keep
# the Xcode defaults. Both paths use the same optimized Release settings.
limits=()
if [[ "${GITHUB_ACTIONS:-}" = true ]]; then
    limits=(-jobs 2 COMPILER_INDEX_STORE_ENABLE=NO)
fi
xcodebuild ${limits[@]+"${limits[@]}"} -project PikPak.xcodeproj -scheme PikPak -configuration Release \
    -destination 'generic/platform=iOS' -sdk iphoneos -derivedDataPath "$derived" \
    -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build

# Stage only the installed app and its embedded extensions. Keep the last
# verified archive intact if the new build or an integrity check fails.
stage="$(mktemp -d "$out/.package.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/Payload"
ditto --norsrc --noextattr "$derived/Build/Products/Release-iphoneos/PikPak.app" "$stage/Payload/PikPak.app"
name="PikPak-unsigned.ipa"
ditto -c -k --norsrc --noextattr --keepParent "$stage/Payload" "$stage/$name"
python3 Scripts/verify-ipa.py "$stage/$name"
(
    cd "$stage"
    shasum -a 256 "$name" > "$name.sha256"
    shasum -a 256 -c "$name.sha256"
)
mv "$stage/$name" "$stage/$name.sha256" "$out/"
echo "Unsigned device build: $out/$name"
cat "$out/$name.sha256"
