import importlib.util
import json
from pathlib import Path

import pytest
from PIL import Image

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/capture_ios_screenshots.py"
SPEC = importlib.util.spec_from_file_location("screenshots", SCRIPT)
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)
SCENES = module.SCENES
package_device = module.package_device


def test_screenshot_jobs_install_only_the_runtime_the_device_uses():
    workflow = (SCRIPT.parents[1] / ".github/workflows/app-store-screenshots.yml").read_text()
    assert "python3 scripts/ensure_ios_runtimes.py '${{ matrix.runtime }}'" in workflow
    for family, (_, _, version) in module.DEVICES.items():
        assert f"- device: {family}\n            runtime: '{version}'" in workflow


def test_capture_launch_uses_prebuilt_test_run(tmp_path, monkeypatch):
    from subprocess import CompletedProcess

    commands = []

    def record(command, **kwargs):
        commands.append(command)
        return CompletedProcess(command, 0)

    monkeypatch.setattr(module.subprocess, "run", record)
    test_run = tmp_path / "TracyMarketing_iphonesimulator27.1-arm64.xctestrun"
    module.xcodebuild(tmp_path / "build.log", "build-for-testing")
    module.xcodebuild(tmp_path / "test.log", "test-without-building", test_run=test_run)
    build, launch = commands
    assert build[build.index("-scheme") + 1] == "TracyMarketing"
    assert "ARCHS=arm64" in build
    assert "-xctestrun" not in build
    assert launch[launch.index("-xctestrun") + 1] == str(test_run)
    assert "-project" not in launch and "-scheme" not in launch
    assert launch[-1] == "test-without-building"


def captures(tmp_path, size=(8, 16)):
    export = tmp_path / "export"
    export.mkdir()
    attachments = []
    for scene in SCENES:
        filename = f"{scene}.png"
        Image.new(
            "RGBA", size, (220, 220, 220, 255) if scene == "01-today" else (20, 40, 60, 255)
        ).save(export / filename)
        attachments.append(
            {
                "exportedFileName": filename,
                "suggestedHumanReadableName": f"marketing-{scene}.png",
                "isAssociatedWithFailure": False,
            }
        )
    (export / "manifest.json").write_text(json.dumps([{"attachments": attachments}]))
    return export


def test_package_requires_full_set_and_removes_alpha(tmp_path):
    export = captures(tmp_path)
    target = tmp_path / "ready"
    manifest = package_device(export, target, (8, 16))
    assert len(manifest) == len(SCENES)
    for entry in manifest:
        with Image.open(target / entry["file"]) as image:
            assert image.mode == "RGB"
            assert image.size == (8, 16)
        assert len(entry["sha256"]) == 64


@pytest.mark.parametrize("expected", [(16, 32), (16, 8)])
def test_package_rejects_wrong_dimensions(tmp_path, expected):
    with pytest.raises(ValueError, match="expected"):
        package_device(captures(tmp_path), tmp_path / "ready", expected)


@pytest.mark.parametrize("problem", ["missing", "duplicate", "failed"])
def test_package_rejects_incomplete_or_failed_capture(tmp_path, problem):
    export = captures(tmp_path)
    path = export / "manifest.json"
    data = json.loads(path.read_text())
    items = data[0]["attachments"]
    if problem == "missing":
        items.pop()
    elif problem == "duplicate":
        items.append(items[0])
    else:
        items[0]["isAssociatedWithFailure"] = True
    path.write_text(json.dumps(data))
    with pytest.raises(ValueError):
        package_device(export, tmp_path / "ready", (8, 16))


def test_package_rejects_inactive_black_display(tmp_path):
    export = captures(tmp_path)
    Image.new("RGB", (8, 16), (0, 0, 0)).save(export / f"{SCENES[0]}.png")
    with pytest.raises(ValueError, match="inactive display"):
        package_device(export, tmp_path / "ready", (8, 16))


def test_resource_diagnostic_timeout_does_not_prevent_cleanup(tmp_path, monkeypatch):
    import subprocess

    def timeout(command, **kwargs):
        raise subprocess.TimeoutExpired(command, kwargs["timeout"])

    monkeypatch.setattr(module.subprocess, "run", timeout)
    path = tmp_path / "resources.log"
    module.record_host_resources(path)
    assert path.read_text().count("Resource diagnostic failed") == 4


def test_capture_bridge_cannot_terminate_app(tmp_path, monkeypatch):
    from urllib.error import HTTPError
    from urllib.request import Request, urlopen

    monkeypatch.setattr(module, "DERIVED_DATA", tmp_path)
    bundle = (
        tmp_path
        / "Build/Products/Debug-iphonesimulator"
        / "TracyMarketingTests-Runner.app/PlugIns/TracyMarketingTests.xctest"
    )
    bundle.mkdir(parents=True)

    def unexpected_command(*args, **kwargs):
        pytest.fail(f"Capture bridge must not run process-control commands: {args}")

    monkeypatch.setattr(module, "run", unexpected_command)
    server = module.start_native_capture("dedicated-simulator", tmp_path)
    try:
        request = Request(f"http://127.0.0.1:{server.server_port}/terminate", method="POST")
        with pytest.raises(HTTPError) as rejected:
            urlopen(request, timeout=5)
        assert rejected.value.code == 501
    finally:
        server.shutdown()
        server.server_close()


def test_package_rejects_light_image_in_dark_scene(tmp_path):
    export = captures(tmp_path)
    Image.new("RGB", (8, 16), (220, 220, 220)).save(export / "05-dark.png")
    with pytest.raises(ValueError, match="distinct appearances"):
        package_device(export, tmp_path / "ready", (8, 16))
