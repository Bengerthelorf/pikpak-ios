#!/bin/bash
# Build the shared sources in isolation so a main-app-only type cannot leak
# into a smaller extension target and pass the regular SwiftPM suite.
set -euo pipefail
cd "$(dirname "$0")/.."

common=(PikPak/Kit/AppGroup.swift)
provider=(PikPak/Kit/{Files,Support,JSON,Crypto,ContentID,FilesGrant,FilesCatalog,HTTP}.swift)
flags=(-typecheck -parse-as-library -swift-version 5 -strict-concurrency=targeted)
if [[ "$(uname -s)" == Darwin ]]; then
    sim_sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
    compiler=(xcrun --sdk iphonesimulator swiftc -sdk "$sim_sdk"
              -target "$(uname -m)-apple-ios18.0-simulator" -application-extension)
    "${compiler[@]}" "${flags[@]}" -module-name PikPakShare "${common[@]}" ShareExtension/*.swift
    "${compiler[@]}" "${flags[@]}" -module-name PikPakWidget "${common[@]}" Widget/*.swift
    "${compiler[@]}" "${flags[@]}" -module-name PikPakFiles -D PIKPAK_FILE_PROVIDER "${provider[@]}" FileProvider/*.swift
    echo "Type-checked all three extension source groups against the iOS Simulator SDK."
else
    modules="$(swift build --show-bin-path)/LinuxCrypto.build"
    if [[ ! -f "$modules/module.modulemap" ]]; then
        swift build --target LinuxCrypto
    fi
    swiftc "${flags[@]}" -module-name ExtensionSupport "${common[@]}"
    swiftc "${flags[@]}" -module-name FilesSupport -D PIKPAK_FILE_PROVIDER \
        -I Config/CSQLite -I "$modules" "${provider[@]}"
    echo "Type-checked both portable source groups. The extension entry points require an iOS SDK."
fi
