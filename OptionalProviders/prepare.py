#!/usr/bin/env python3
"""Build optional static data providers without modifying the pinned Go module cache."""
import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import shlex
import tempfile


def invoke(*args):
    return subprocess.check_output(args, text=True).strip()


def go(*args):
    return invoke("go", *args)


MODULE = "github.com/metatube-community/metatube-sdk-go"
SRC = Path(__file__).resolve().parent
ROOT = SRC.parent
LIB = "PikPakCatalog"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--offline", action="store_true", help="Use only the existing Go module cache")
target = parser.add_mutually_exclusive_group()
target.add_argument("--host-test", action="store_true", help="Build a host archive without enabling the Xcode option")
target.add_argument("--device-only", action="store_true", help="Build only the arm64 iPhoneOS archive for packaging")
args = parser.parse_args()
if not args.host_test and platform.system() != "Darwin":
    parser.error("The iOS archive requires macOS and Xcode. Use --host-test for a local smoke test.")
os.chdir(SRC)
os.environ.update(GOENV="off", GOWORK="off", GOTELEMETRY="off", GOTOOLCHAIN="local", CGO_ENABLED="1")
if args.offline:
    os.environ["GOPROXY"] = "off"
output = ROOT / "build" / ("HostCatalog" if args.host_test else "iOSCatalog")
output.mkdir(parents=True, exist_ok=True)
flags = []
source = Path(json.loads(go("mod", "download", "-json", MODULE))["Dir"])
go("mod", "verify")


def prepare(temp):
    sdk = temp / "sdk"
    for file in source.rglob("*"):
        if file.is_file() and (file.name in ("go.mod", "go.sum", "LICENSE") or
                               file.suffix in (".go", ".graphql") and not file.name.endswith("_test.go")):
            dest = sdk / file.relative_to(source)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(file, dest)
    (sdk / "ioshttp").mkdir()
    shutil.copyfile("ioshttp.go.in", sdk / "ioshttp/transport.go")

    def patch(path, original, replacement, add_import=True):
        dest = sdk / path
        body = dest.read_text()
        if body.count(original) != 1:
            raise SystemExit(f"Review SDK transport changes in {path}")
        if add_import and f'"{MODULE}/ioshttp"' not in body:
            body = body.replace("import (", f'import (\n\t"{MODULE}/ioshttp"', 1)
        dest.write_text("// Modified for PikPak iOS HTTPS policy.\n" + body.replace(original, replacement))

    patch("provider/internal/scraper/scraper.go", "\treturn s\n}", "\ts.c.WithTransport(ioshttp.Transport)\n\treturn s\n}")
    patch("common/fetch/fetch.go", "return New(c.StandardClient(), cfg)",
          "c.HTTPClient.Transport = ioshttp.Transport\n\tc.HTTPClient.Timeout = 9*time.Second\n\tc.RetryMax = 0\n\treturn New(c.StandardClient(), cfg)")
    patch("common/fetch/fetch.go", "InsecureSkipVerify = true", "InsecureSkipVerify = false", False)
    patch("provider/tokyo-hot/tokyo-hot.go", "InsecureSkipVerify: true", "InsecureSkipVerify: false", False)
    patch("provider/fanza/fanza.go", "&http.Client{}", "&http.Client{Transport: ioshttp.Transport, Timeout: 9*time.Second}")
    patch("provider/fc2db/fc2db.go", "&http.Client{Timeout:", "&http.Client{Transport: ioshttp.Transport, Timeout:")
    patch("provider/1pondo/core/core.go", "Transport: http.DefaultTransport.(*http.Transport).Clone(),", "Transport: ioshttp.Transport,")
    mod = temp / "metadata.mod"
    mod.write_text(Path("go.mod").read_text() + f"\nreplace {MODULE} => {json.dumps(str(sdk))}\n")
    shutil.copyfile("go.sum", mod.with_suffix(".sum"))
    flags.extend(["-mod=readonly", "-modfile=" + str(mod), "-buildvcs=false", "-tags=wasm2go"])


def archive(directory):
    directory.mkdir(parents=True, exist_ok=True)
    result = directory / ("lib" + LIB + ".a")
    go("build", *flags, "-p=3", "-trimpath", "-buildmode=c-archive", "-ldflags=-s -w", "-o", str(result), ".")
    return result


def licenses(file):
    modules = go("list", *flags, "-deps", "-f", "{{if .Module}}{{.Module.Path}}|{{.Module.Dir}}{{end}}", ".")
    with file.open("w") as out:
        print("MetaTube SDK Go v1.4.1. iOS changes restrict transport and timeouts.", file=out)
        goroot = Path(go("env", "GOROOT"))
        native = goroot / "LICENSE"
        if not native.is_file() and goroot.name == "libexec":
            native = goroot.parent / "LICENSE"
        print("\nGo runtime\n", native.read_text(), file=out)
        for row in sorted(set(modules.splitlines())):
            name, _, folder = row.partition("|")
            if not folder or name == "pikpak-ios.local/metadata":
                continue
            for legal in sorted(Path(folder).iterdir()):
                if legal.is_file() and legal.stem.lower() in ("license", "licence", "notice", "copying"):
                    print("\n", name, legal.name, "\n", legal.read_text(errors="replace"), file=out)


with tempfile.TemporaryDirectory(prefix="catalog-") as scratch:
    work = Path(scratch)
    prepare(work)
    if args.host_test:
        subprocess.run(["go", "test", *flags, "-p=3", "."], check=True)
        archive(output)
        licenses(output / "notices.txt")
    else:
        for sdk in (["iphoneos"] if args.device_only else ["iphoneos", "iphonesimulator"]):
            minimum = "18.0" + ("-simulator" if sdk == "iphonesimulator" else "")
            root = invoke("xcrun", "--sdk", sdk, "--show-sdk-path")
            os.environ.update(GOOS="ios", CC=invoke("xcrun", "--sdk", sdk, "--find", "clang"))
            archives = []
            for arch in (["arm64"] if sdk == "iphoneos" else ["arm64", "x86_64"]):
                arguments = shlex.join(["-target", f"{arch}-apple-ios{minimum}", "-isysroot", root])
                os.environ.update(GOARCH="amd64" if arch == "x86_64" else "arm64",
                                  CGO_CFLAGS=arguments, CGO_LDFLAGS=arguments)
                archives.append(str(archive(work / sdk / arch)))
            folder = output / sdk
            folder.mkdir(exist_ok=True)
            target = folder / ("lib" + LIB + ".a")
            if len(archives) == 1:
                shutil.copyfile(archives[0], target)
            else:
                invoke("xcrun", "lipo", "-create", *archives, "-output", str(target))
        licenses(ROOT / "PikPak/Resources/Licenses/metadata-go.txt")
    headers = output / "include"
    headers.mkdir(exist_ok=True)
    shutil.copyfile(SRC / "CMetaTube.h", headers / "CMetaTube.h")
    shutil.copyfile(SRC / "module.modulemap", headers / "module.modulemap")
    if not args.host_test:
        condition = "[sdk=iphoneos*]" if args.device_only else ""
        (ROOT / "Config/Providers.xcconfig").write_text(
            f'CATALOG_HEADERS{condition} = $(SRCROOT)/build/iOSCatalog/include\n'
            f'CATALOG_LIBRARY{condition} = $(SRCROOT)/build/iOSCatalog/$(PLATFORM_NAME)\n'
        )
print("Created", output)
