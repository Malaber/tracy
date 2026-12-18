"""Verify that XCTest ran the complete intended suite on the requested simulator."""

import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess


def ui_tests():
    root = Path(__file__).resolve().parents[1] / "ios/TracyIOS/UITests"
    return {
        name
        for source in root.rglob("*.swift")
        for name in re.findall(r"^\s*func\s+(test\w+)\s*\(\s*\)", source.read_text(), re.M)
    }


def test_cases(nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case":
            yield node["name"].removesuffix("()"), node["result"]
        else:
            yield from test_cases(node.get("children", []))


def read_cases(bundle, build, device_id):
    report = json.loads(
        subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle)],
            timeout=60,
        )
    )
    devices = report["devices"]
    if (
        len(devices) != 1
        or devices[0]["platform"] != "iOS Simulator"
        or devices[0]["osBuildNumber"] != build
        or devices[0]["deviceId"].casefold() != device_id.casefold()
    ):
        raise ValueError(f"Expected simulator {device_id} build {build}, got {devices}")
    cases = Counter(test_cases(report["testNodes"]))
    if not cases:
        raise ValueError(f"No test cases in {bundle}")
    return cases


def verify_results(bundles, build, device_id, expected):
    actual = Counter()
    for bundle in bundles:
        actual.update(read_cases(bundle, build, device_id))

    # This one strict XCTExpectFailure proves that the contrast audit detects
    # a deliberately broken fixture. No other case may skip or fail.
    required = Counter(
        (
            name,
            (
                "Expected Failure"
                if name == "testContrastAuditRejectsVisibleLowContrast"
                else "Passed"
            ),
        )
        for name in expected
    )
    if not required or actual != required:
        raise ValueError(f"Missing results: {required - actual}. Unexpected: {actual - required}")
    print(f"Verified {required.total()} XCTest results on {device_id} ({build})", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True)
    parser.add_argument("--device-id", required=True)
    parser.add_argument("bundles", nargs="+", type=Path)
    args = parser.parse_args()
    verify_results(args.bundles, args.build, args.device_id, ui_tests())
