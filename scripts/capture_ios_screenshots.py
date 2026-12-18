"""Capture actual native UI; validate and package Apple-sized, opaque PNGs."""

import argparse
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import threading
import json
import plistlib
from pathlib import Path
import re
import subprocess
import shutil
import tempfile
import sys
import time
import zipfile

from PIL import Image, ImageStat

from ensure_ios_runtimes import RUNTIMES, runtime_path
from verify_ios_results import verify_results

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios/TracyIOS"
DERIVED_DATA = ROOT / "e2e-artifacts/ios-marketing-derived-data"
DEVICES = {
    "iphone-6.3": ("iPhone 18 Pro", (1206, 2622), "27.2"),
    "ipad-13": ("iPad Pro 13-inch (M5)", (2064, 2752), "27.2"),
    "iphone-duo-outer": ("iPhone Duo", (1398, 2034), "27.1"),
    "iphone-duo-inner": ("iPhone Duo", (2853, 2007), "27.1"),
}
SCENES = (
    "01-today",
    "02-entry",
    "03-recent-days",
    "04-offline",
    "05-dark",
    "06-statistics",
    "07-settings",
    "08-empty-day",
    "09-completed-day",
    "10-month-forecast",
)


def run(*args, timeout=120):
    result = subprocess.run(args, text=True, capture_output=True, timeout=timeout)
    if result.returncode:
        print(result.stdout + result.stderr, file=sys.stderr, flush=True)
        result.check_returncode()
    return result.stdout.strip()


def record_host_resources(path):
    """Keep comparable host evidence alongside build logs, even on failed runs."""
    with path.open("a") as log:
        for command in (
            ("date", "-u"),
            ("sysctl", "hw.memsize", "hw.logicalcpu"),
            ("vm_stat",),
            ("memory_pressure", "-Q"),
        ):
            try:
                result = subprocess.run(command, text=True, capture_output=True, timeout=10)
                log.write(f"$ {' '.join(command)}\n{result.stdout}{result.stderr}\n")
            except (OSError, subprocess.TimeoutExpired) as error:
                log.write(f"Resource diagnostic failed: {error}\n")


def xcodebuild(log_path, *arguments, test_run=None):
    """Keep full build logs and surface the failure context in the Actions log."""
    # Resolve the package graph only at build time. Once the simulator is up,
    # launch the prebuilt test bundle without loading the Xcode project again.
    target = (
        ["-xctestrun", str(test_run)]
        if test_run is not None
        else [
            "-project",
            str(IOS / "TracyApp.xcodeproj"),
            "-scheme",
            "TracyMarketing",
            "-derivedDataPath",
            str(DERIVED_DATA),
            "ARCHS=arm64",
            "CODE_SIGNING_ALLOWED=NO",
        ]
    )
    with log_path.open("w") as log:
        result = subprocess.run(
            [
                "xcodebuild",
                *target,
                "-parallel-testing-enabled",
                "NO",
                "-collect-test-diagnostics",
                "never",
                *arguments,
            ],
            stdout=log,
            stderr=subprocess.STDOUT,
            timeout=1500 if test_run else 300,
        )
    if result.returncode:
        print("\n".join(log_path.read_text().splitlines()[-80:]), file=sys.stderr, flush=True)
        result.check_returncode()


def validated_rgb(source, scene, dimensions):
    with Image.open(source) as image:
        if image.size != dimensions:
            raise ValueError(f"{scene}: expected {dimensions}, got {image.size}")
        rgb = image.convert("RGB")
        extrema = rgb.getextrema()
        if max(high for low, high in extrema) <= 8 or all(low == high for low, high in extrema):
            raise ValueError(f"Blank or inactive display: {scene}")
        return rgb


def package_transitions(export, evidence):
    """Keep the original PNG for each step of the Duo editor fold sequence."""
    evidence.mkdir(parents=True)
    remaining = set(enumerate((0, 180, 90, 180, 0, 180)))
    for test in json.loads((export / "manifest.json").read_text()):
        for attachment in test["attachments"]:
            name = attachment["suggestedHumanReadableName"]
            if not name.startswith("Duo-editor-pose-"):
                continue
            match = re.fullmatch(r"Duo-editor-pose-(\d+)-(\d+)(?:_[\w-]+)?\.png", name)
            if not match or attachment["isAssociatedWithFailure"]:
                raise ValueError(f"Invalid Duo transition: {name}")
            step, angle = map(int, match.groups())
            if (step, angle) not in remaining:
                raise ValueError(f"Duplicate or unexpected Duo transition: {name}")
            remaining.remove((step, angle))
            family = "iphone-duo-outer" if angle == 0 else "iphone-duo-inner"
            source = export / attachment["exportedFileName"]
            validated_rgb(source, name, DEVICES[family][1])
            shutil.copyfile(source, evidence / name)
    if remaining:
        raise ValueError(f"Missing Duo transitions: {sorted(remaining)}")


def package_device(export, destination, dimensions):
    """Accept exactly one successful capture of every expected scene, at native resolution."""
    destination.mkdir(parents=True)
    found = {}
    for test in json.loads((export / "manifest.json").read_text()):
        for attachment in test["attachments"]:
            name = attachment["suggestedHumanReadableName"]
            if not name.startswith("marketing-"):
                continue
            scene = name.removeprefix("marketing-").split("_", 1)[0].removesuffix(".png")
            if scene not in SCENES:
                raise ValueError(f"Unexpected screenshot: {name}")
            if scene in found or attachment["isAssociatedWithFailure"]:
                raise ValueError(f"Duplicate or failed screenshot: {scene}")
            target = destination / f"{scene}.png"
            validated_rgb(export / attachment["exportedFileName"], scene, dimensions).save(target)
            found[scene] = {
                "file": target.name,
                "width": dimensions[0],
                "height": dimensions[1],
                "sha256": hashlib.sha256(target.read_bytes()).hexdigest(),
            }
    if set(found) != set(SCENES):
        raise ValueError(f"Missing screenshots: {set(SCENES) - set(found)}")
    # Both scenes show Today. Check a broad luminance difference rather than
    # exact pixels so OS typography/layout changes do not invalidate captures.
    luminance = {}
    for scene in ("01-today", "05-dark"):
        with Image.open(destination / f"{scene}.png") as image:
            luminance[scene] = ImageStat.Stat(image.convert("L")).mean[0]
    if luminance["01-today"] - luminance["05-dark"] < 40:
        raise ValueError("Light and dark Today captures do not show distinct appearances")
    return [found[scene] for scene in SCENES]


def prepare_simulator(identifier):
    """Keep first-boot migration and app installation outside XCTest's launch deadline."""
    app = DERIVED_DATA / "Build/Products/Debug-iphonesimulator/Tracy.app"
    print(f"Waiting for simulator {identifier} to finish booting", flush=True)
    run("xcrun", "simctl", "bootstatus", identifier, "-b", timeout=480)
    print(f"Installing Tracy on {identifier}", flush=True)
    run("xcrun", "simctl", "install", identifier, str(app), timeout=360)
    run("xcrun", "simctl", "get_app_container", identifier, "de.malaber.tracy", "app")


def set_status_bar(identifier):
    run(
        "xcrun",
        "simctl",
        "status_bar",
        identifier,
        "override",
        "--time",
        "09:41",
        "--dataNetwork",
        "wifi",
        "--wifiMode",
        "active",
        "--wifiBars",
        "3",
        "--batteryState",
        "charged",
        "--batteryLevel",
        "100",
        timeout=30,
    )


def start_native_capture(identifier, *, inner=False):
    """Control the dedicated simulator for the local XCTest runner."""

    class CaptureHandler(BaseHTTPRequestHandler):
        def do_GET(self):
            scene = self.path.removeprefix("/")
            started = time.monotonic()
            try:
                self.capture(scene)
            except (BrokenPipeError, ConnectionResetError) as error:
                print(f"{scene} disconnected: {error}", file=sys.stderr, flush=True)
            except Exception as error:
                print(f"{scene} failed: {error}", file=sys.stderr, flush=True)
                self.send_error(500, str(error))
            finally:
                print(f"{scene} took {time.monotonic() - started:.1f}s", flush=True)

        def capture(self, scene):
            if inner and scene in {"pose/0", "pose/90", "pose/180"}:
                run(
                    "xcrun",
                    "simctl",
                    "spawn",
                    identifier,
                    str(ROOT / "e2e-artifacts/app-store/duo-hinge"),
                    scene.split("/")[1],
                )
                self.send_response(200)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            pose_image = inner and scene in {"pose-image/0", "pose-image/90", "pose-image/180"}
            if scene not in SCENES and not pose_image:
                self.send_error(404)
                return
            print(f"Capturing native frame {scene}", flush=True)
            if scene == SCENES[0]:
                set_status_bar(identifier)
            display = "primary-1" if inner and scene != "pose-image/0" else "primary"
            # Xcode 27.1 writes a literal "-" for stdout. Use a fresh path for
            # every pose, then discard the file before sending the original PNG.
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "frame.png"
                run(
                    "xcrun",
                    "simctl",
                    "io",
                    identifier,
                    "screenshot",
                    f"--display={display}",
                    str(path),
                    timeout=120,
                )
                data = path.read_bytes()
            if not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError(f"Invalid PNG from display {display}")
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *_args):
            pass

    server = HTTPServer(("127.0.0.1", 0), CaptureHandler)
    bundle = (
        DERIVED_DATA
        / "Build/Products/Debug-iphonesimulator"
        / "TracyMarketingTests-Runner.app/PlugIns/TracyMarketingTests.xctest"
    )
    (bundle / "capture-port.txt").write_text(str(server.server_port))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument(
        "--device",
        choices=DEVICES,
        action="append",
        help="Capture selected device families; defaults to all",
    )
    args = parser.parse_args()
    output = ROOT / "e2e-artifacts/app-store"
    output.mkdir(parents=True, exist_ok=True)
    resource_log = output / "host-resources.log"
    record_host_resources(resource_log)
    if run("xcodebuild", "-version") != "Xcode 27.1\nBuild version 27A9275":
        raise SystemExit("Screenshot captures require Xcode 27.1 build 27A9275")
    profiles = args.device or DEVICES
    bundles = {name: runtime_path(DEVICES[name][2], DEVICES[name][0]) for name in profiles}
    hinge = output / "duo-hinge"
    if any("duo" in name for name in profiles):
        run(
            "xcrun",
            "--sdk",
            "iphonesimulator",
            "clang",
            "-target",
            "arm64-apple-ios27.1-simulator",
            "-fobjc-arc",
            "-framework",
            "Foundation",
            str(ROOT / "scripts/duo_hinge.m"),
            "-o",
            str(hinge),
        )
    # Compile before booting CoreSimulator, as in the regular native CI job.
    # This avoids concurrent compiler and simulator startup on the smaller CI host.
    print("Building screenshot runner", flush=True)
    xcodebuild(
        output / "build-for-testing.log",
        "-destination",
        "generic/platform=iOS Simulator",
        "build-for-testing",
    )
    test_runs = list((DERIVED_DATA / "Build/Products").glob("TracyMarketing_*-arm64.xctestrun"))
    if len(test_runs) != 1:
        raise RuntimeError(f"Expected one TracyMarketing test run, found {test_runs}")
    manifest = {
        "version": args.version,
        "commit": run("git", "rev-parse", "HEAD"),
        "locale": "en-US",
        "xcode": "27.1 (27A9275)",
        "runtimes": {
            version: [f"com.apple.CoreSimulator.SimRuntime.iOS-{version.replace('.', '-')}", build]
            for version, build in RUNTIMES.items()
        },
        "content": "Synthetic local UI-test data; real app screens, no live account",
        "devices": {},
    }
    with tempfile.TemporaryDirectory(dir=output, delete=False) as temporary:
        stage = Path(temporary)
        package = stage / "screenshots"
        for family in profiles:
            device, dimensions, version = DEVICES[family]
            test = {
                "ipad-13": "testCaptureIPad",
                "iphone-duo-inner": "testCaptureDuoInner",
            }.get(family, "testCapture")
            print(f"Capturing {family}: {device}", flush=True)
            identifier = run(
                "xcrun", "simctl", "create", "Tracy marketing", device, bundles[family]
            )
            result = stage / f"{family}.xcresult"
            capture_server = None
            try:
                devices = json.loads(run("xcrun", "simctl", "list", "devices", "--json"))
                simulator = next(
                    d
                    for group in devices["devices"].values()
                    for d in group
                    if d["udid"] == identifier
                )
                preferences = (
                    Path(simulator["dataPath"]) / "Library/Preferences/.GlobalPreferences.plist"
                )
                preferences.parent.mkdir(parents=True, exist_ok=True)
                values = plistlib.loads(preferences.read_bytes()) if preferences.exists() else {}
                values.update(AppleLanguages=["en"], AppleLocale="en_US")
                preferences.write_bytes(plistlib.dumps(values))
                prepare_simulator(identifier)
                if "duo" in family:
                    run("xcrun", "simctl", "ui", identifier, "appearance", "light")
                    run(
                        "xcrun",
                        "simctl",
                        "spawn",
                        identifier,
                        str(hinge),
                        "180" if family.endswith("inner") else "0",
                    )
                capture_server = start_native_capture(identifier, inner=family.endswith("inner"))
                record_host_resources(resource_log)
                print(f"Starting {test} on {identifier}", flush=True)
                xcodebuild(
                    output / f"{family}-build.log",
                    "-destination-timeout",
                    "180",
                    "-destination",
                    f"platform=iOS Simulator,id={identifier}",
                    "-resultBundlePath",
                    str(result),
                    "-test-timeouts-enabled",
                    "YES",
                    "-default-test-execution-time-allowance",
                    "1200",
                    f"-only-testing:TracyMarketingTests/MarketingScreenshots/{test}",
                    "test-without-building",
                    test_run=test_runs[0],
                )
            finally:
                record_host_resources(resource_log)
                if capture_server:
                    capture_server.shutdown()
                    capture_server.server_close()
                # Xcode can already have shut the device down. Delete handles
                # both states, whereas an extra shutdown fails on a stopped one.
                print(f"Removing the temporary {family} simulator", flush=True)
                run("xcrun", "simctl", "delete", identifier, timeout=180)

            # The xcresult contains every PNG. Release simulator resources
            # before decoding and validating full-resolution iPad images.
            print(f"Exporting and validating {family}", flush=True)
            verify_results([result], RUNTIMES[version], identifier, {test})
            export = stage / f"{family}-attachments"
            run(
                "xcrun",
                "xcresulttool",
                "export",
                "attachments",
                "--path",
                str(result),
                "--output-path",
                str(export),
            )
            manifest["devices"][family] = package_device(
                export, package / "en-US" / family, dimensions
            )
            if family.endswith("inner"):
                package_transitions(export, package / "review/duo-transitions")
        (package / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        suffix = "-" + "-".join(args.device) if args.device else ""
        archive = output / f"tracy-app-store-{args.version}{suffix}.zip"
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as bundle:
            for path in sorted(package.rglob("*")):
                if path.is_file():
                    bundle.write(path, path.relative_to(package))
        # Keep convenient PNGs alongside the uploadable archive.
        with zipfile.ZipFile(archive) as bundle:
            bundle.extractall(output / args.version)
        print(f"App Store screenshots: {archive}", flush=True)
    shutil.rmtree(stage)


if __name__ == "__main__":
    main()
