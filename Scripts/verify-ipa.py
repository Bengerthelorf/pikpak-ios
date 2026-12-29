#!/usr/bin/env python3
"""Inspect a PikPak unsigned device build without extracting or running it."""
import argparse
import copy
import hashlib
import plistlib
import stat
import struct
import sys
import tempfile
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


def verify(path, app_only=False):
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
        expected = {} if app_only else PLUGINS
        require(extensions == {name + ".appex" for name in expected}, "unexpected or missing extensions")
        if app_only:
            require(not any(name.startswith(APP + "/PlugIns/") for name in files), "unexpected PlugIns directory")
        info = plistlib.loads(archive.read(APP + "/Info.plist"))
        identifier = info["CFBundleIdentifier"]
        require(identifier and "$" not in identifier and info["CFBundlePackageType"] == "APPL",
                "invalid application identifier or bundle type")
        for product in ["PikPak", *expected]:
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
        print(f"Verified {identifier} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})"
              f" for iOS arm64, unsigned app with {len(expected)} extensions.")


def export_app_only(source, destination):
    """Remove just the embedded extension bundles from a verified unsigned build."""
    require(destination.suffix == ".ipa" and source.resolve() != destination.resolve(),
            "choose a separate .ipa file for the app-only build")
    with tempfile.TemporaryDirectory(dir=destination.parent) as folder:
        output = Path(folder) / destination.name
        with ZipFile(source) as full:
            keep = [item for item in full.infolist() if not item.filename.startswith(APP + "/PlugIns/")]
            with ZipFile(output, "w") as app:
                for item in keep:
                    app.writestr(copy.copy(item), full.read(item))
            verify(output, app_only=True)
            with ZipFile(output) as app:
                require(app.namelist() == [item.filename for item in keep], "unexpected files")
                for item in keep:
                    require(app.read(item.filename) == full.read(item), f"changed file: {item.filename}")
                    require(app.getinfo(item.filename).external_attr == item.external_attr,
                            f"changed permissions: {item.filename}")
        checksum = output.with_suffix(".ipa.sha256")
        checksum.write_text(hashlib.sha256(output.read_bytes()).hexdigest() + "  " + destination.name + "\n")
        output.replace(destination)
        checksum.replace(destination.with_suffix(".ipa.sha256"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--app-only", action="store_true", help="Expect the build without embedded extensions")
    mode.add_argument("--export-app-only", type=Path, metavar="OUTPUT.ipa",
                      help="Also save an app-only IPA and checksum from a verified full IPA")
    try:
        args = parser.parse_args()
        verify(args.ipa, args.app_only)
        if args.export_app_only:
            export_app_only(args.ipa, args.export_app_only)
    except (OSError, ValueError, BadZipFile, KeyError, struct.error, plistlib.InvalidFileException) as error:
        sys.exit(f"Invalid unsigned IPA: {error}")
