#!/usr/bin/env python3
"""Check sample screens or record system transitions in a disposable Simulator."""
import argparse
from contextlib import contextmanager
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
SCENARIOS = ("testTabSelectionAndSeasonSurviveRoundTrip", "testPrimaryPlayFollowsTheSelectedSeason")
LOCATIONS = ("library", "firstSeason", "secondSeason", "drive", "transfers", "offline", "settings")
SIM = ["xcrun", "simctl"]


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def devices():
    return json.loads(output(*SIM, "list", "devices", "-j"))["devices"]


def select_template(rows, family):
    choices = []
    for runtime, entries in rows.items():
        match = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
        if not match or int(match[1]) < 18:
            continue
        for row in entries:
            kind = row.get("deviceTypeIdentifier", "")
            if row.get("isAvailable") and kind.startswith("com.apple.CoreSimulator.SimDeviceType." + family + "-"):
                # Prefer current phones and a mid-sized tablet on like runtimes.
                model = re.search(r"iPhone-(\d+)", kind)
                rank = int(model[1]) if model else int("11-inch" in kind)
                choices.append((int(match[1]), int(match[2]), rank, runtime, kind))
    if not choices:
        raise RuntimeError(f"Install an iOS 18 or newer {family} simulator in Xcode.")
    major, minor, _, runtime, kind = max(choices)
    return major, minor, runtime, kind


@contextmanager
def new_device(rows, runtime, kind):
    # Only a new, empty device may be recorded. Never boot, record or remove
    # an existing simulator, even if it has the correct name or is booted.
    name = "PikPak Motion " + uuid.uuid4().hex[:12]
    existing = {entry["udid"].lower() for items in rows.values() for entry in items}
    device = str(uuid.UUID(output(*SIM, "create", name, kind, runtime))).upper()
    if device.lower() in existing:
        raise RuntimeError("The simulator identifier was already present.")
    owned = any(row["udid"].upper() == device and row["name"] == name and row["deviceTypeIdentifier"] == kind
                for row in devices().get(runtime, []))
    if not owned:
        raise RuntimeError(f"Could not verify the new simulator {name}. Check Xcode's Devices and Simulators.")
    try:
        yield device
    finally:
        subprocess.run(SIM + ["shutdown", device], check=False, capture_output=True)
        if subprocess.run(SIM + ["delete", device], check=False).returncode:
            print(f"Remove the temporary simulator {name} in Xcode.", file=sys.stderr)


@contextmanager
def recording(device, folder):
    movie = folder / "PikPak.mov"
    with (folder / "simctl.log").open("wb") as log:
        writer = subprocess.Popen(SIM + ["io", device, "recordVideo", "--codec=h264", str(movie)],
                                  stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            time.sleep(1)
            if writer.poll() is not None:
                raise RuntimeError(f"Could not start the recording. See {folder / 'simctl.log'}")
            yield
            if writer.poll() is not None:
                raise RuntimeError("Simulator recording ended before the tests finished.")
        finally:
            if writer.poll() is None:
                writer.send_signal(signal.SIGINT)  # simctl flushes the movie on interrupt
                try:
                    writer.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    writer.terminate()
                    writer.wait(timeout=10)
                    raise RuntimeError("Simulator could not finish writing the movie.")
    if not movie.exists() or movie.stat().st_size < 4096:
        raise RuntimeError(f"No usable movie. See {folder / 'simctl.log'}")
    print(f"Review {movie}")


def capture_frame(device, pid, image, checker):
    # Even after simctl launch succeeds a cold simulator can show just the
    # status bar and a spinner. Keep the original, unmodified system PNG.
    deadline = time.monotonic() + 150
    while True:
        os.kill(pid, 0)  # Probe existence without sending a signal.
        image.unlink(missing_ok=True)
        subprocess.run(SIM + ["io", device, "screenshot", str(image)], check=True, timeout=210)
        os.kill(pid, 0)
        with image.open("rb") as stream:
            if stream.read(8) != b"\x89PNG\r\n\x1a\n":
                raise RuntimeError(f"Invalid simulator PNG for {image.name}")
        result = subprocess.run([str(checker), str(image)], timeout=30)
        if result.returncode == 0:
            return
        if result.returncode != 1:
            raise RuntimeError(f"Could not read the simulator screenshot {image.name}")
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Still waiting for page content in {image.name}")
        print(f"Loading {image.name}, retrying after 10 seconds", flush=True)
        time.sleep(10)


def capture_launches(build, device, folder):
    # A separate launch check makes it possible to distinguish a crash at
    # startup from an XCTest runner or accessibility query that timed out.
    app = ROOT / "build/DerivedData/Build/Products/Debug-iphonesimulator/PikPak.app"
    checker = folder / "check-launch-frame"
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "Scripts/check-launch-frame.swift",
                    "-o", str(checker)], check=True)
    subprocess.run(build + ["build"], check=True)
    bundle = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]
    subprocess.run(SIM + ["bootstatus", device, "-b"], check=True, timeout=900)
    subprocess.run(SIM + ["install", device, str(app)], check=True, timeout=300)
    for n, location in enumerate(LOCATIONS, 1):
        print("Starting", location, flush=True)
        proc = subprocess.run(SIM + ["launch", "--terminate-running-process", device, bundle,
                                     "-sample-workspace", "-sample-start=" + location,
                                     "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"],
                              check=True, text=True, stdout=subprocess.PIPE, timeout=210)
        pid = int(proc.stdout.strip().rsplit(":", 1)[-1])
        print(f"Simulator launched {location}, process {pid}", flush=True)
        # On a cold GitHub-hosted simulator both SpringBoard and the first
        # frame can be slow even after the launch request has returned.
        time.sleep(35 if n == 1 else 25)
        image = folder / f"{n:02d}-{location}.png"
        capture_frame(device, pid, image, checker)
        print(f"Captured {image.name}", flush=True)


def record(family, launch=False):
    os.chdir(ROOT)
    subprocess.run([sys.executable, "Scripts/verify-project.py"], check=True)
    rows = devices()
    major, minor, runtime, kind = select_template(rows, family)
    version = output("xcodebuild", "-version")
    sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
    info = f"{version}\nSDK {sdk}\niOS {major}.{minor}\n{kind}\n"
    print(info, flush=True)
    if min(major, int(sdk.split(".")[0])) < 26:
        print("For Liquid Glass use Xcode 26 or newer and an iOS 26 or newer runtime.", flush=True)
    parent = ROOT / "build" / "Acceptance"
    parent.mkdir(exist_ok=True, parents=True)
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    folder = Path(tempfile.mkdtemp(dir=parent, prefix=f"{stamp}-{family}-"))
    (folder / "environment.txt").write_text(info + "\n".join(LOCATIONS if launch else SCENARIOS) + "\n")
    print(f"Saving results in {folder}", flush=True)
    with new_device(rows, runtime, kind) as device:
        build = ["xcodebuild", "-project", "PikPak.xcodeproj", "-scheme", "PikPak",
                 "-configuration", "Debug", "-derivedDataPath", str(ROOT / "build/DerivedData"),
                 "-destination", "platform=iOS Simulator,id=" + device,
                 "-parallel-testing-enabled", "NO"]
        if launch:
            return capture_launches(build, device, folder)
        subprocess.run(build + ["build-for-testing"], check=True)
        subprocess.run(SIM + ["bootstatus", device, "-b"], check=True)
        tests = ["-only-testing:PikPakUITests/PikPakUITests/" + name for name in SCENARIOS]
        with recording(device, folder):
            subprocess.run(build + ["-resultBundlePath", str(folder / "PikPak.xcresult"),
                                    "test-without-building"] + tests, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--family", choices=("iPhone", "iPad"), default="iPhone")
    parser.add_argument("--launch", action="store_true", help="Launch sample screens without an XCTest runner")
    args = parser.parse_args()
    try:
        record(args.family, args.launch)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
