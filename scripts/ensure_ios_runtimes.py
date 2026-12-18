"""Install missing pinned runtimes and resolve an exact simulator bundle for a device."""

import argparse
import json
import os
from pathlib import Path
import subprocess

# The SDK is still 27.1. The 27.2 runtime supports ordinary iPhone and iPad
# devices and avoids the hosted 27.0 simulator hang (actions/runner-images#15374).
RUNTIMES = {"27.2": "24B8117", "27.1": "24A94425"}


def installed_runtime(version):
    result = subprocess.run(
        ["xcrun", "simctl", "list", "runtimes", "--json"],
        check=True,
        capture_output=True,
        text=True,
        timeout=90,
    )
    identifier = "com.apple.CoreSimulator.SimRuntime.iOS-" + version.replace(".", "-")
    return next(
        (
            runtime
            for runtime in json.loads(result.stdout)["runtimes"]
            if runtime["identifier"] == identifier
            and runtime["buildversion"] == RUNTIMES[version]
            and runtime["isAvailable"]
        ),
        None,
    )


def runtime_path(version, device):
    # Multiple builds can share the same identifier. simctl accepts the
    # specific .simruntime bundle path, so select the build we verified.
    runtime = installed_runtime(version)
    if runtime is None:
        raise RuntimeError(f"Missing iOS {version} ({RUNTIMES[version]})")
    if device not in {model["name"] for model in runtime["supportedDeviceTypes"]}:
        raise RuntimeError(f"{device} unavailable on iOS {version} ({RUNTIMES[version]})")
    return runtime["bundlePath"]


def ensure(version):
    if not installed_runtime(version):
        result = subprocess.run(
            [
                "xcodebuild",
                "-downloadPlatform",
                "iOS",
                "-buildVersion",
                RUNTIMES[version],
                "-architectureVariant",
                "arm64",
            ],
            check=False,
            timeout=600,
        )
        # Xcode may return 70 for a cached download. Availability is authoritative.
        if not installed_runtime(version):
            raise RuntimeError(
                f"iOS {version} ({RUNTIMES[version]}) unavailable after download "
                f"(exit {result.returncode})"
            )
    print(f"Verified iOS {version} ({RUNTIMES[version]})", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("versions", nargs="+", choices=RUNTIMES)
    parser.add_argument("--device", help="Resolve a device's exact simulator runtime for CI")
    args = parser.parse_args()
    if args.device and len(args.versions) != 1:
        parser.error("--device takes a single runtime version")
    for version in args.versions:
        ensure(version)
    if args.device:
        path = runtime_path(args.versions[0], args.device)
        print(f"Selected {path} for {args.device}")
        if "GITHUB_OUTPUT" in os.environ:
            with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
                print(f"bundle={path}", file=output)
