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


def test_capture_waits_for_boot_and_preinstalls_on_selected_device(tmp_path, monkeypatch):
    commands = []
    monkeypatch.setattr(module, "DERIVED_DATA", tmp_path)
    monkeypatch.setattr(module, "run", lambda *args, **kwargs: commands.append(args))
    module.prepare_simulator("isolated")
    app = tmp_path / "Build/Products/Debug-iphonesimulator/Tracy.app"
    assert commands == [
        ("xcrun", "simctl", "bootstatus", "isolated", "-b"),
        ("xcrun", "simctl", "install", "isolated", str(app)),
        ("xcrun", "simctl", "get_app_container", "isolated", "de.malaber.tracy", "app"),
    ]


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
        image = Image.new(
            "RGBA", size, (220, 220, 220, 255) if scene == "01-today" else (20, 40, 60, 255)
        )
        image.putpixel((0, 0), (50, 50, 50, 255))
        image.save(export / filename)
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


@pytest.mark.parametrize("problem", ["missing", "duplicate", "failed", "wrong-name"])
def test_package_rejects_incomplete_or_failed_capture(tmp_path, problem):
    export = captures(tmp_path)
    path = export / "manifest.json"
    data = json.loads(path.read_text())
    items = data[0]["attachments"]
    if problem == "missing":
        items.pop()
    elif problem == "duplicate":
        items.append(items[0])
    elif problem == "wrong-name":
        items[0]["suggestedHumanReadableName"] = "marketing-01-today-other.png"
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


@pytest.fixture
def capture_bundle(tmp_path, monkeypatch):
    monkeypatch.setattr(module, "DERIVED_DATA", tmp_path)
    bundle = (
        tmp_path
        / "Build/Products/Debug-iphonesimulator"
        / "TracyMarketingTests-Runner.app/PlugIns/TracyMarketingTests.xctest"
    )
    bundle.mkdir(parents=True)
    return bundle


def test_capture_bridge_cannot_terminate_app(monkeypatch, capture_bundle):
    from urllib.error import HTTPError
    from urllib.request import Request, urlopen

    def unexpected_command(*args, **kwargs):
        pytest.fail(f"Capture bridge must not run process-control commands: {args}")

    monkeypatch.setattr(module, "run", unexpected_command)
    server = module.start_native_capture("dedicated-simulator")
    try:
        request = Request(f"http://127.0.0.1:{server.server_port}/terminate", method="POST")
        with pytest.raises(HTTPError) as rejected:
            urlopen(request, timeout=5)
        assert rejected.value.code == 501
    finally:
        server.shutdown()
        server.server_close()


@pytest.mark.parametrize("inner", [False, True])
def test_capture_selects_active_display_after_launch(monkeypatch, capture_bundle, inner):
    from urllib.error import HTTPError
    from urllib.request import urlopen

    commands = []

    png = b"\x89PNG\r\n\x1a\nframe"

    def frame(*args, timeout):
        commands.append((args, timeout))
        if args[2] == "io":
            Path(args[-1]).write_bytes(png)

    monkeypatch.setattr(module, "run", frame)
    server = module.start_native_capture("simulator", inner=inner)
    try:
        base = f"http://127.0.0.1:{server.server_port}"
        assert not commands
        scenes = list(SCENES[:2])
        displays = ["primary", "primary"]
        if inner:
            scenes.extend(["pose-image/0", "pose-image/90", "pose-image/180"])
            displays = ["primary-1", "primary-1", "primary", "primary-1", "primary-1"]
        else:
            with pytest.raises(HTTPError) as rejected:
                urlopen(base + "/pose/180", timeout=5)
            assert rejected.value.code == 404
        for scene in scenes:
            with urlopen(f"{base}/{scene}", timeout=5) as response:
                assert response.read() == png
        assert [args[2] for args, _ in commands] == ["status_bar"] + ["io"] * len(scenes)
        for (args, timeout), display in zip(commands[1:], displays, strict=True):
            assert args[3:6] == ("simulator", "screenshot", f"--display={display}")
            assert Path(args[-1]).suffix == ".png"
            assert not Path(args[-1]).exists()
            assert timeout == 120
    finally:
        server.shutdown()
        server.server_close()


@pytest.mark.parametrize("failure", ["timed out", "Invalid PNG"])
def test_frame_error_identifies_scene_without_retry(monkeypatch, capture_bundle, capsys, failure):
    from urllib.error import HTTPError
    from urllib.request import urlopen

    calls = []

    def capture(*args, timeout):
        calls.append(args)
        if failure == "timed out":
            raise module.subprocess.TimeoutExpired(args, timeout)
        Path(args[-1]).write_bytes(b"not a PNG")

    monkeypatch.setattr(module, "run", capture)
    server = module.start_native_capture("simulator", inner=True)
    try:
        with pytest.raises(HTTPError) as rejected:
            urlopen(f"http://127.0.0.1:{server.server_port}/pose-image/0", timeout=5)
        assert rejected.value.code == 500
        assert len(calls) == 1
        diagnostic = capsys.readouterr().err
        assert "pose-image/0 failed" in diagnostic and failure in diagnostic
    finally:
        server.shutdown()
        server.server_close()


def test_package_rejects_light_image_in_dark_scene(tmp_path):
    export = captures(tmp_path)
    (export / "05-dark.png").write_bytes((export / "01-today.png").read_bytes())
    with pytest.raises(ValueError, match="distinct appearances"):
        package_device(export, tmp_path / "ready", (8, 16))


@pytest.mark.parametrize("fault", [None, "missing", "duplicate", "failed", "wrong-panel", "blank"])
def test_duo_transition_sequence(tmp_path, monkeypatch, fault):
    for panel, size in (("outer", (8, 16)), ("inner", (16, 12))):
        monkeypatch.setitem(module.DEVICES, f"iphone-duo-{panel}", ("iPhone Duo", size, "27.1"))
    items = []
    for step, angle in enumerate([0, 180, 90, 180, 0, 180]):
        name = f"Duo-editor-pose-{step}-{angle}_0_A4EC-0000.png"
        size = (8, 16) if angle == 0 or fault == "wrong-panel" else (16, 12)
        image = Image.new("RGB", size, "white")
        if fault != "blank":
            image.putpixel((0, 0), (0, 0, 0))
        image.save(tmp_path / name)
        items.append(
            {
                "suggestedHumanReadableName": name,
                "exportedFileName": name,
                "isAssociatedWithFailure": fault == "failed",
            }
        )
    if fault == "missing":
        items.pop()
    if fault == "duplicate":
        items.append(items[0])
    (tmp_path / "manifest.json").write_text(json.dumps([{"attachments": items}]))
    evidence = tmp_path / "evidence"
    if fault:
        with pytest.raises(ValueError):
            module.package_transitions(tmp_path, evidence)
    else:
        module.package_transitions(tmp_path, evidence)
        assert len(list(evidence.glob("*.png"))) == 6
        for item in items:
            name = item["exportedFileName"]
            assert (evidence / name).read_bytes() == (tmp_path / name).read_bytes()
