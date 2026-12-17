import importlib.util
from pathlib import Path
from unittest.mock import Mock

import pytest

TASKS_PATH = Path(__file__).resolve().parents[1] / "tasks.py"
TASKS_SPEC = importlib.util.spec_from_file_location("tasks", TASKS_PATH)
assert TASKS_SPEC is not None
assert TASKS_SPEC.loader is not None
tasks = importlib.util.module_from_spec(TASKS_SPEC)
TASKS_SPEC.loader.exec_module(tasks)


def test_prebuilt_ui_run_preserves_results_and_test_selection(tmp_path, monkeypatch):
    monkeypatch.setattr(tasks, "IOS_DERIVED_DATA", tmp_path)
    context = Mock()
    tasks.build_ios_simulator.body(context, for_testing=True)
    assert "ARCHS=arm64 build-for-testing" in context.run.call_args.args[0]
    with pytest.raises(RuntimeError, match="Expected one arm64 Tracy test run"):
        tasks.check_ios_ui.body(context, prebuilt=True)
    products = tmp_path / "Build/Products"
    products.mkdir(parents=True)
    run = products / "Tracy_iphonesimulator27.1-arm64.xctestrun"
    run.touch()
    tasks.check_ios_ui.body(context, prebuilt=True, only="TracyUITests/Example")
    command = context.run.call_args.args[0]
    assert f"-xctestrun {run}" in command
    assert f"-resultBundlePath {tmp_path}/Logs/Test/Tracy-" in command
    assert "-only-testing:TracyUITests/Example" in command
    assert "-project" not in command and command.endswith("test-without-building")


def test_latest_stable_version_defaults_before_first_release():
    assert tasks._latest_stable_version_from_tags(["v0.1.1-rc.4", "notes"]) == "0.1.0"


def test_main_version_uses_next_available_patch():
    assert tasks._compute_version_values(
        "main",
        42,
        ["v0.1.1", "v0.1.2", "v0.1.3-rc.2"],
    ) == {
        "base_version": "0.1.3",
        "release_version": "0.1.3",
        "git_tag": "v0.1.3",
    }


def test_branch_version_skips_existing_release_candidates():
    assert tasks._compute_version_values(
        "codex/ci",
        7,
        ["v0.1.2", "v0.1.3-rc.7", "v0.1.3-rc.8"],
    ) == {
        "base_version": "0.1.3",
        "release_version": "0.1.3-rc.9",
        "git_tag": "v0.1.3-rc.9",
    }


def test_github_output_is_written_when_configured(tmp_path: Path, monkeypatch):
    output = tmp_path / "github-output"
    monkeypatch.setenv("GITHUB_OUTPUT", str(output))

    tasks._write_github_output({"release_version": "1.2.3", "git_tag": "v1.2.3"})

    assert output.read_text(encoding="utf-8") == ("release_version=1.2.3\ngit_tag=v1.2.3\n")


def test_compute_version_requires_ci_context(monkeypatch):
    for name in ("REF_NAME", "GITHUB_REF_NAME", "RUN_NUMBER", "GITHUB_RUN_NUMBER"):
        monkeypatch.delenv(name, raising=False)
    with pytest.raises(ValueError, match="REF_NAME"):
        tasks.compute_version.body(None)


def test_deployment_defaults_to_latest_ghcr_image():
    compose = Path("docker-compose.yml").read_text(encoding="utf-8")
    dockerfile = Path("Dockerfile").read_text(encoding="utf-8")

    assert "ghcr.io/malaber/tracy:latest" in compose
    assert "pull_policy: always" in compose
    assert "ARG TRACY_VERSION" in dockerfile
    assert "SETUPTOOLS_SCM_PRETEND_VERSION=${TRACY_VERSION}" in dockerfile


def test_ios_version_shares_release_tag_sequence():
    assert tasks._ios_release_version(["v0.1.6"], []) == "0.3.0"
    assert tasks._ios_release_version(["v0.1.6", "v0.1.7"], ["v0.1.7"]) == "0.1.7"
    assert tasks._ios_release_version(["v0.2.0"], ["v0.2.0"]) == "0.2.0"
    assert tasks._ios_release_version(["v0.2.7"], []) == "0.3.0"
    assert tasks._ios_release_version(["v0.3.0"], []) == "0.3.1"


def test_explicit_minor_release_floor_then_patch_sequence():
    assert (
        tasks._compute_version_values("main", 1, ["v0.1.10"], minimum="0.2.0")["release_version"]
        == "0.2.0"
    )
    assert (
        tasks._compute_version_values("main", 1, ["v0.2.0"], minimum="0.2.0")["release_version"]
        == "0.2.1"
    )
    assert (
        tasks._compute_version_values("feature", 2, ["v0.1.10"], minimum="0.2.0")["release_version"]
        == "0.2.0-rc.2"
    )
    with pytest.raises(ValueError):
        tasks._compute_version_values("main", 1, [], minimum="broken")
