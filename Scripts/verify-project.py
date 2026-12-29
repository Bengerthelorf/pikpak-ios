#!/usr/bin/env python3
"""Portable checks for the files that Xcode needs, using only Python's standard library."""
import ast
import hashlib
import json
import plistlib
import re
import struct
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
XCODE = ROOT / "PikPak.xcodeproj"
RESOURCES = ROOT / "PikPak/Resources"


def require(test, message):
    if not test:
        sys.exit("Project check failed: " + message)


def read_plist(path):
    with path.open("rb") as handle:
        return plistlib.load(handle)


def project():
    text = (XCODE / "project.pbxproj").read_text()
    objects = dict(re.findall(r"^\t\t([A-F0-9]{24}) /\* [^\n]+? \*/ = \{\n(.*?)^\t\t\};", text, re.S | re.M))
    references = set(re.findall(r"\b[A-F0-9]{24}\b", text))
    require(references == set(objects), f"unresolved references {references - set(objects)}")
    targets = {}
    for name, folder in (("PikPak", "PikPak"), ("PikPakShare", "ShareExtension"),
                         ("PikPakWidget", "Widget"), ("PikPakFiles", "FileProvider"), ("PikPakUITests", "UITests")):
        found = [(k, v) for k, v in objects.items() if "isa = PBXNativeTarget;" in v and f"name = {name};" in v]
        require(len(found) == 1, f"{name} target")
        key, value = found[0]
        targets[name] = key
        require(any("PBXFileSystemSynchronizedRootGroup;" in block and f"path = {folder};" in block
                    and gid in value for gid, block in objects.items()), f"{name} source folder")
        files = list((ROOT / folder).rglob("*.swift"))
        require(files, f"{folder} sources")
        count = sum(bool(re.search(r"^\s*@main\b", file.read_text(), re.M)) for file in files)
        require(count == int(folder in ("PikPak", "Widget")), f"{folder} entry point")
        if folder in ("ShareExtension", "Widget", "FileProvider"):
            require(f"{name}.appex in Embed App Extensions" in text, f"{name} embedding")
            phases = [body for id_, body in objects.items() if id_ in value and "isa = PBXSourcesBuildPhase;" in body]
            require(len(phases) == 1, "sources phase")
            if folder == "FileProvider":
                for shared in ["Support", "Crypto", "JSON", "HTTP", "Files", "FilesCatalog", "FilesGrant", "ContentID"]:
                    require(shared + ".swift in Sources" in phases[0], shared)
                require("Session.swift in Sources" not in phases[0], "provider must not include sign-in")
            else:
                require("AppGroup.swift in Sources" in phases[0], f"{name} shared source")
    for variant, title in [(False, "PikPak"), (True, "PikPak Sample")]:
        scheme = ET.parse(XCODE / f"xcshareddata/xcschemes/{title}.xcscheme")
        for element in scheme.iter("BuildableReference"):
            require(element.get("BlueprintIdentifier") == targets.get(element.get("BlueprintName")), "shared scheme")
        require(scheme.find(".//TestableReference/BuildableReference").get("BlueprintName") == "PikPakUITests", "UI tests")
        launch = scheme.find("LaunchAction")
        require(launch.get("buildConfiguration") == "Debug", "Debug launch")
        require(launch.find(".//BuildableReference").get("BlueprintIdentifier") == targets["PikPak"], "app launch")
        enabled = [a.get("argument") for a in launch.iter("CommandLineArgument") if a.get("isEnabled") == "YES"]
        require(enabled == (["-sample-workspace", "-sample-start=library"] if variant else []), title + " arguments")
        if variant:
            require(scheme.find("TestAction").get("shouldUseLaunchSchemeArgsEnv") == "NO", "isolated UI tests")
    ui = (ROOT / "UITests/PikPakUITests.swift").read_text()
    script = (ROOT / "Scripts/test-ios.sh").read_text()
    selected = set(re.findall(r"^ +(?P<test>test[A-Za-z0-9]+)$", script, re.M))
    methods = re.split(r"@MainActor func (test\w+)\(\)", ui)
    cases = dict(zip(methods[1::2], methods[2::2]))
    captures = {name for name, body in cases.items() if "capture(" in body}
    require(captures and captures <= selected <= set(cases), "visual test selection must include all screenshot tests")
    motion = ast.parse((ROOT / "Scripts/record-motion.py").read_text())
    scenarios = next(ast.literal_eval(node.value) for node in motion.body if isinstance(node, ast.Assign)
                     and getattr(node.targets[0], "id", None) == "SCENARIOS")
    require(len(scenarios) == 2 and set(scenarios) <= selected, "motion scenarios must select visual UI tests")
    require(all("launch()" in cases[name] for name in scenarios), "motion scenarios launch isolated sample data")
    print(f"{len(cases)} UI tests with {len(selected)} selected for native visual review.")
    resolved = json.loads((ROOT / "Package.resolved").read_text())["pins"]
    other = json.loads((XCODE / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())
    require(resolved == other["pins"], "inconsistent SwiftPM lock files")
    for package in resolved:
        version = package["state"]["version"]
        require(package["location"] in text and f"version = {version};" in text, "dependency pin")
        require(f'exact: "{version}"' in (ROOT / "Package.swift").read_text(), "SwiftPM package version")
    require((ROOT / "Config/CZlib/module.modulemap").is_file() and '"-lz"' in text, "zlib")
    require(text.count("ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;") == 2, "app icon set for Debug and Release")
    for key, number in [("APP_ENTITLEMENTS", 4), ("MAIN_ENTITLEMENTS", 2), ("PROVIDER_ENTITLEMENTS", 2)]:
        require(text.count(f'CODE_SIGN_ENTITLEMENTS = "$({key})"') == number, key)
    print("Xcode project references, two shared schemes, five targets and SwiftPM versions are consistent.")


def composer_icon():
    package = RESOURCES / "AppIcon.icon"
    data = json.loads((package / "icon.json").read_text())
    require(data["supported-platforms"]["squares"] == "shared", "iPhone and iPad icon")
    assets = package / "Assets"
    layers = [layer for group in data["groups"] for layer in group["layers"]]
    require([layer["image-name"] for layer in layers] == ["Folder.svg", "Expression.svg"],
            "icon layers and ordering")
    require({path.name for path in assets.iterdir()} == {layer["image-name"] for layer in layers},
            "icon asset names")
    for layer in layers:
        name = layer["image-name"]
        doc = ET.parse(assets / name).getroot()
        require(doc.get("viewBox") == "0 0 1024 1024", name + " dimensions")
        require(layer.get("glass") and doc.find("{*}path") is not None, name + " vector artwork")
        for element in doc.iter():
            require(element.tag.split("}")[-1] in {"svg", "g", "path"}, name + " path-only artwork")
            require(not any("href" in k or "url(" in v for k, v in element.attrib.items()),
                    name + " no remote references")


def resources():
    for name, package in [("Info", "APPL"), ("Share", "XPC!"), ("Widget", "XPC!")]:
        info = read_plist(ROOT / "Config" / (name + ".plist"))
        require(info["CFBundlePackageType"] in (package, "$(PRODUCT_BUNDLE_PACKAGE_TYPE)"), name + " bundle type")
        require(info["PikPakAppGroup"] == "$(APP_GROUP)", name + " group")
        if name == "Info":
            require(info["NSSupportsLiveActivities"] and "audio" in info["UIBackgroundModes"], "iOS capabilities")
            require("pikpak-ios" in info["CFBundleURLTypes"][0]["CFBundleURLSchemes"], "widget links")
            require("NSFaceIDUsageDescription" in info and "NSPhotoLibraryAddUsageDescription" in info and "NSPhotoLibraryUsageDescription" in info, "usage prompts")
        else:
            require("NSExtensionPointIdentifier" in info["NSExtension"], "extension identifier")
    groups = read_plist(ROOT / "Config/Groups.entitlements")
    require(groups["com.apple.security.application-groups"] == ["$(APP_GROUP)"], "shared App Group ID")
    main = read_plist(ROOT / "Config/Info.plist")
    require(not main.get("UIDesignRequiresCompatibility"),
            "the app must allow the SDK's current system appearance")
    require(main.get("UIUserInterfaceStyle", "Automatic") == "Automatic", "respect system appearance")
    require({"processing", "fetch", "audio"} <= set(main["UIBackgroundModes"]), "background modes")
    tasks = {"folder-backup", "follow-updates"}
    require(set(main["BGTaskSchedulerPermittedIdentifiers"]) == {
        "$(PRODUCT_BUNDLE_IDENTIFIER)." + item for item in tasks
    }, "permitted background tasks")
    registry = (ROOT / "PikPak/App/ScheduledWork.swift").read_text()
    require(all('= "' + item + '"' in registry for item in tasks), "registered task identifiers")
    provider = read_plist(ROOT / "Config/Provider.plist")
    require(provider["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.fileprovider-nonui", "Files extension")
    for config in ("Full", "Provider"):
        grants = read_plist(ROOT / "Config" / (config + ".entitlements"))
        # The first access group is the Security framework's default. Keep it
        # private to each product, even when the shared Files grant is enabled.
        require(grants["keychain-access-groups"] == [
            "$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)",
            "$(AppIdentifierPrefix)$(BASE_BUNDLE_ID).files-access",
        ], config + " private default keychain group")
        expected = ["$(FILES_GROUP)"] if config == "Provider" else ["$(APP_GROUP)", "$(FILES_GROUP)"]
        require(grants["com.apple.security.application-groups"] == expected, config + " containers")
        for file in (main, provider):
            require(file["PikPakFilesKeychain"] in grants["keychain-access-groups"], "isolated Files credential group")
            require(file["PikPakFilesGroup"] in grants["com.apple.security.application-groups"], "Files container")
    require("keychain-access-groups" not in groups, "widgets and shares must not have provider credentials")
    require("$(FILES_GROUP)" not in groups["com.apple.security.application-groups"], "separate Files directory")
    require(read_plist(ROOT / "FileProvider/PrivacyInfo.xcprivacy")["NSPrivacyTracking"] is False,
            "Files extension tracking")
    for group in ("PikPak", "Widget", "ShareExtension", "FileProvider", "UITests"):
        files = list((ROOT / group).rglob("*.swift"))
        require(len(files) == len({file.name.casefold() for file in files}), group + " source names")
        require(not (ROOT / group / "Info.plist").exists(), group + " Info.plist must not be bundled twice")
    for folder in [RESOURCES, ROOT / "Widget", ROOT / "ShareExtension"]:
        manifest = read_plist(folder / "PrivacyInfo.xcprivacy")
        require(manifest["NSPrivacyTracking"] is False, str(folder) + " tracking")
        for language in ("en", "zh-Hant", "zh-Hans"):
            require((folder / (language + ".lproj") / "Localizable.strings").is_file(), str(folder) + " " + language)
    for language in ("en", "zh-Hant", "zh-Hans"):
        prompts = (RESOURCES / (language + ".lproj") / "InfoPlist.strings").read_text()
        for reason in ("NSFaceIDUsageDescription", "NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"):
            require(f'"{reason}" = "' in prompts, language + " " + reason)
    for path in RESOURCES.rglob("*.json"):
        json.loads(path.read_text())
    accent = RESOURCES / "Assets.xcassets/AccentColor.colorset/Contents.json"
    colors = json.loads(accent.read_text())["colors"]
    require(any(c.get("idiom") == "universal" and c.get("color", {}).get("reference") == "systemBlueColor"
                for c in colors) and all("components" not in c.get("color", {}) for c in colors),
            "use dynamic UIKit system blue across appearances")
    composer_icon()
    icons = RESOURCES / "Assets.xcassets/AppIcon.appiconset"
    for image in json.loads((icons / "Contents.json").read_text())["images"]:
        png = (icons / image["filename"]).read_bytes()
        require(png[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">II", png[16:24]) == (1024, 1024)
                and png[25] == 2, "opaque 1024px icon")
    movie = (RESOURCES / "Lake.mp4").read_bytes()
    require(movie[4:8] == b"ftyp" and b"avc1" in movie and b"soun" not in movie,
            "offline H.264 video fixture without an audio track")
    require(hashlib.sha256(movie).hexdigest() == "68c2f0cae064cfdaa1feab259c724ecbc8f2314d3013aeee9f059a73df7aa7af",
            "offline video fixture, also used to check GCID and video dimensions")
    for stage, checksum in enumerate([
        "aeef912a5818bde21887c3020ef28e5ac79313b99eee44bd7649e363733fb226",
        "f326d27317b75e1b60afce3ee0ce62bde1121e6f9e125512d1e79a12e5604916",
    ], 1):
        model = RESOURCES / "Models" / f"mulut-stage-{stage}.rgba"
        require(hashlib.sha256(model.read_bytes()).hexdigest() == checksum, model.name)
    require((ROOT / "NOTICE").read_bytes() == (RESOURCES / "Licenses/Attribution.txt").read_bytes(), "attribution")
    for file in ("Licenses/Apache-2.0.txt", "Licenses/anime4k_dog.txt", "Licenses/mulut.txt", "SwiftSoup-LICENSE.txt"):
        require((RESOURCES / file).stat().st_size > 500, file)
    print("Info plists, extension metadata, localization, privacy manifests, both icon formats, test video and both video models verified.")


if __name__ == "__main__":
    project()
    resources()
