#!/usr/bin/env python3
"""Record system tab, navigation, picker and sheet transitions in a disposable Simulator."""
import argparse
from contextlib import contextmanager
import datetime
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
SCENARIOS = ("testTabSelectionAndSeasonSurviveRoundTrip", "testPrimaryPlayFollowsTheSelectedSeason")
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


def record(family):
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
    (folder / "environment.txt").write_text(info + "\n".join(SCENARIOS) + "\n")
    print(f"Saving results in {folder}", flush=True)
    with new_device(rows, runtime, kind) as device:
        build = ["xcodebuild", "-project", "PikPak.xcodeproj", "-scheme", "PikPak",
                 "-configuration", "Debug", "-derivedDataPath", str(ROOT / "build/DerivedData"),
                 "-destination", "platform=iOS Simulator,id=" + device,
                 "-parallel-testing-enabled", "NO"]
        subprocess.run(build + ["build-for-testing"], check=True)
        subprocess.run(SIM + ["bootstatus", device, "-b"], check=True)
        tests = ["-only-testing:PikPakUITests/PikPakUITests/" + name for name in SCENARIOS]
        with recording(device, folder):
            subprocess.run(build + ["-resultBundlePath", str(folder / "PikPak.xcresult"),
                                    "test-without-building"] + tests, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--family", choices=("iPhone", "iPad"), default="iPhone")
    args = parser.parse_args()
    try:
        record(args.family)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
