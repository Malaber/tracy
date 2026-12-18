import json

import pytest

import verify_ios_results as results


@pytest.fixture
def report(monkeypatch):
    data = {
        "devices": [{"deviceId": "AB", "platform": "iOS Simulator", "osBuildNumber": "24B8117"}],
        "testNodes": [
            {
                "nodeType": "Test Suite",
                "children": [
                    {"nodeType": "Test Case", "name": "testBooking()", "result": "Passed"},
                    {
                        "nodeType": "Test Case",
                        "name": "testContrastAuditRejectsVisibleLowContrast()",
                        "result": "Expected Failure",
                    },
                ],
            }
        ],
    }
    monkeypatch.setattr(results.subprocess, "check_output", lambda *a, **k: json.dumps(data))
    return data


def verify():
    results.verify_results(
        ["tests.xcresult"],
        "24B8117",
        "ab",
        {"testBooking", "testContrastAuditRejectsVisibleLowContrast"},
    )


def test_full_ui_suite_includes_project_review_and_accessibility_control(report):
    assert {
        "testCheckoutAndReviewProjectTotalsAfterRelaunch",
        "testContrastAuditRejectsVisibleLowContrast",
    } <= results.ui_tests()
    verify()


def test_split_results_require_complete_disjoint_cases_on_same_simulator(report, monkeypatch):
    cases = report["testNodes"][0]["children"]
    expected = {"testBooking", "testContrastAuditRejectsVisibleLowContrast"}

    def read(command, **kwargs):
        name = command[-1]
        selected = {"ui": cases[:1], "audit": cases[1:], "empty": []}
        return json.dumps({**report, "testNodes": selected[name]})

    monkeypatch.setattr(results.subprocess, "check_output", read)
    results.verify_results(["ui", "audit"], "24B8117", "AB", expected)
    for bundles in (["ui"], ["audit", "ui", "audit"], ["ui", "empty", "audit"]):
        with pytest.raises(ValueError):
            results.verify_results(bundles, "24B8117", "AB", expected)


@pytest.mark.parametrize(
    "fault",
    [
        "wrong-id",
        "wrong-build",
        "multiple",
        "missing",
        "duplicate",
        "Failed",
        "Skipped",
        "Expected Failure",
        "control-passed",
    ],
)
def test_incorrect_or_incomplete_run_fails(report, fault):
    cases = report["testNodes"][0]["children"]
    if fault == "wrong-id":
        report["devices"][0]["deviceId"] = "CD"
    elif fault == "wrong-build":
        report["devices"][0]["osBuildNumber"] = "24A434"
    elif fault == "multiple":
        report["devices"] *= 2
    elif fault == "missing":
        cases.pop()
    elif fault == "duplicate":
        cases.append(cases[0])
    elif fault == "control-passed":
        cases[1]["result"] = "Passed"
    else:
        cases[0]["result"] = fault
    with pytest.raises(ValueError):
        verify()
