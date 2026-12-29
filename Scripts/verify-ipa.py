#!/usr/bin/env python3
"""Inspect a PikPak unsigned device build without extracting or running it."""
import argparse
import json
import plistlib
import re
import stat
import struct
import sys
from pathlib import Path, PurePosixPath
from zipfile import BadZipFile, ZipFile

APP = "Payload/PikPak.app"
PLUGINS = {
    "PikPakWidget": ("widget", "com.apple.widgetkit-extension"),
    "PikPakShare": ("share", "com.apple.share-services"),
    "PikPakFiles": ("files", "com.apple.fileprovider-nonui"),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def device_executable(archive, name):
    """The project builds single-architecture arm64 executables for iOS 18+."""
    entry = archive.getinfo(name)
    require((entry.external_attr >> 16) & 0o111, f"missing execute bit on {name}")
    with archive.open(entry) as stream:
        magic, arch, _, file_type, count, size, _, _ = struct.unpack("<8I", stream.read(32))
        require((magic, arch, file_type) == (0xFEEDFACF, 0x0100000C, 2),
                f"expected arm64 Mach-O executable in {name}")
        require(size <= min(entry.file_size - 32, 16 << 20), f"invalid load commands in {name}")
        commands = stream.read(size)
    offset = 0
    platform = None
    for _ in range(count):
        command, length = struct.unpack_from("<II", commands, offset)
        require(8 <= length <= size - offset, f"invalid load command in {name}")
        require(command != 0x1D, f"embedded code signature in {name}")
        if command == 0x32:  # LC_BUILD_VERSION distinguishes iOS from an arm64 simulator.
            require(length >= 24 and platform is None, f"invalid platform command in {name}")
            platform = struct.unpack_from("<I", commands, offset + 8)[0]
        offset += length
    require(offset == size and platform == 2, f"{name} was not built for iOS devices")


def verify_catalog(archive):
    source = Path(__file__).resolve().parents[1] / "OptionalProviders/providers.go"
    providers = set(re.findall(rb'"(github.com/metatube-community/metatube-sdk-go/provider/[a-z0-9-]+)"',
                               source.read_bytes()))
    require(len(providers) == 32 and any(p.endswith(b"/gfriends") for p in providers),
            "unexpected provider registry")
    binary = archive.read(f"{APP}/PikPak")
    # Go's PC table retains package-qualified functions even in a stripped
    # archive. Merely shipping the source names or the license is insufficient.
    missing = [p.rsplit(b"/", 1)[1].decode() for p in providers if p + b".init" not in binary]
    require(not missing, "missing provider initializers: " + ", ".join(sorted(missing)))
    notices = archive.read(f"{APP}/metadata-go.txt")
    require(b"MetaTube SDK Go" in notices and b"Go runtime" in notices, "missing Go notices")
    for rule in ("jav321", "javbus", "missav"):
        data = (source.parents[1] / f"PikPak/Resources/Rules/{rule}.json").read_bytes()
        require(archive.read(f"{APP}/{rule}.json") == data, f"wrong bundled rule: {rule}")
    print("Verified 31 embedded movie providers, Gfriends, Go notices and three JSON rules.")


def verify(path, catalog=False, tmdb=False, dandanplay=False, version=None):
    with ZipFile(path) as archive:
        files = archive.namelist()
        require(len(files) == len(set(files)), "duplicate ZIP entry")
        for entry in archive.infolist():
            name = entry.filename
            parts = PurePosixPath(name).parts
            require(name in ("Payload/", APP + "/") or name.startswith(APP + "/"),
                    f"unexpected file outside {APP}: {name}")
            require(".." not in parts and not stat.S_ISLNK(entry.external_attr >> 16),
                    f"unsafe archive path: {name}")
            require("_CodeSignature" not in parts and not name.endswith(".mobileprovision"),
                    f"signing data present: {name}")
        require(archive.testzip() is None, "corrupt ZIP content")
        extensions = {part for name in files for part in name.split("/") if part.endswith(".appex")}
        require(extensions == {name + ".appex" for name in PLUGINS}, "unexpected or missing extensions")
        info = plistlib.loads(archive.read(APP + "/Info.plist"))
        if version:
            require(info["CFBundleShortVersionString"] == version, "unexpected release version")
        identifier = info["CFBundleIdentifier"]
        require(identifier and "$" not in identifier and info["CFBundlePackageType"] == "APPL",
                "invalid application identifier or bundle type")
        for product in ["PikPak", *PLUGINS]:
            bundle = APP
            if product in PLUGINS:
                suffix, point = PLUGINS[product]
                bundle = f"{APP}/PlugIns/{product}.appex"
                plist = plistlib.loads(archive.read(bundle + "/Info.plist"))
                require(plist["CFBundleIdentifier"] == f"{identifier}.{suffix}" and
                        plist["NSExtension"]["NSExtensionPointIdentifier"] == point and
                        plist["CFBundleVersion"] == info["CFBundleVersion"], f"invalid {product} metadata")
            else:
                plist = info
            require("iPhoneOS" in plist["CFBundleSupportedPlatforms"], f"wrong SDK for {product}")
            require(plist["CFBundleExecutable"] == product, f"unexpected executable for {product}")
            device_executable(archive, f"{bundle}/{product}")
        for resource in ("Assets.car", "default.metallib", "Lake.mp4"):
            require(archive.getinfo(f"{APP}/{resource}").file_size > 0, f"empty {resource}")
        for number, size in enumerate((289 * 289 * 4, 1156 * 867 * 4), 1):
            filename = f"mulut-stage-{number}.rgba"
            paths = (f"{APP}/{filename}", f"{APP}/Models/{filename}")
            require(any(name in files and archive.getinfo(name).file_size == size for name in paths),
                    f"missing or invalid {filename}")
        if catalog:
            verify_catalog(archive)
        if tmdb:
            tokens = [name for name in files if name.endswith("/TMDB.token")]
            require(tokens == [f"{APP}/TMDB.token"] and
                    re.fullmatch(rb"[A-Za-z0-9._~+/=-]{32,4096}", archive.read(tokens[0])),
                    "invalid or missing application TMDB credential")
            print("Verified the TMDB credential is packaged in the main app.")
        if dandanplay:
            configs = [name for name in files if name.endswith("/DandanPlay.json")]
            require(configs == [f"{APP}/DandanPlay.json"], "expected DandanPlay only in the main app")
            config = json.loads(archive.read(configs[0]))
            require(isinstance(config, dict) and set(config) == {"appId", "appSecret"} and
                    all(isinstance(v, str) and v.strip() and v.isprintable() for v in config.values()),
                    "invalid DandanPlay credentials")
            print("Verified the DandanPlay credentials are packaged in the main app.")
        print(f"Verified {identifier} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})"
              " for iOS arm64, unsigned app and three extensions.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--catalog", action="store_true")
    parser.add_argument("--tmdb", action="store_true")
    parser.add_argument("--dandanplay", action="store_true")
    parser.add_argument("--version", help="expected marketing version of the packaged app")
    try:
        args = parser.parse_args()
        verify(args.ipa, args.catalog, args.tmdb, args.dandanplay, args.version)
    except (OSError, ValueError, BadZipFile, KeyError, struct.error, plistlib.InvalidFileException) as error:
        sys.exit(f"Invalid unsigned IPA: {error}")
