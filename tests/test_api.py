from datetime import date, datetime

import pytest


@pytest.mark.asyncio
async def test_health_web_meta_and_preferences(client):
    response = await client.get("/health")
    assert response.json() == {"status": "ok"}
    response = await client.get("/")
    assert response.status_code == 303
    assert response.headers["location"] == "/login"
    meta = (await client.get("/api/v1/meta")).json()
    assert meta["timezone"] == "Europe/Berlin"
    assert meta["federal_states"]["NW"] == "North Rhine-Westphalia"

    preferences = (await client.get("/api/v1/preferences")).json()
    assert preferences == {
        "federal_state": "DE",
        "daily_target_minutes": 480,
        "rounding_minutes": 15,
    }
    updated = await client.put(
        "/api/v1/preferences",
        json={"federal_state": "NW", "daily_target_minutes": 450, "rounding_minutes": 5},
    )
    assert updated.json()["federal_state"] == "NW"
    assert (
        await client.put(
            "/api/v1/preferences",
            json={"federal_state": "XX", "daily_target_minutes": 450, "rounding_minutes": 5},
        )
    ).status_code == 422


@pytest.mark.asyncio
async def test_entry_lifecycle_and_statistics(client):
    work_date = "2026-07-17"
    empty = (await client.get(f"/api/v1/entries/{work_date}")).json()
    assert empty["saved"] is False
    assert empty["status"] == "empty"

    response = await client.put(
        f"/api/v1/entries/{work_date}",
        json={
            "check_in": "8",
            "check_out": "17:10",
            "breaks": [
                {"mode": "duration", "duration_minutes": 15},
                {"mode": "range", "start": "12:00", "end": "12:30"},
            ],
            "notes": "Invoice preparation",
        },
    )
    assert response.status_code == 200, response.text
    entry = response.json()
    assert entry["exact_minutes"] == 505
    assert entry["billable_minutes"] == 510
    assert entry["break_minutes"] == 45
    assert entry["status"] == "complete"
    assert entry["notes"] == "Invoice preparation"
    assert len(entry["breaks"]) == 2

    listed = (await client.get(f"/api/v1/entries?start={work_date}&end={work_date}")).json()
    assert listed == [entry]
    stats = (await client.get(f"/api/v1/statistics?period=week&anchor={work_date}")).json()
    assert stats["summary"]["exact_minutes"] == 505
    assert stats["summary"]["billable_minutes"] == 510
    assert stats["summary"]["completed_days"] == 1

    exported = await client.get(f"/api/v1/statistics/export.csv?period=week&anchor={work_date}")
    assert exported.status_code == 200
    assert exported.headers["content-type"].startswith("text/csv")
    assert (
        'attachment; filename="tracy-2026-07-13-2026-07-19.csv"'
        == exported.headers["content-disposition"]
    )
    assert "2026-07-17,Friday,Working day,8.42,8.50,8.00,0.50,Invoice preparation" in exported.text

    assert (await client.delete(f"/api/v1/entries/{work_date}")).status_code == 204
    assert (await client.get(f"/api/v1/entries/{work_date}")).json()["saved"] is False


@pytest.mark.asyncio
async def test_day_off_range_lifecycle_preserves_recorded_work(client):
    first = await client.put(
        "/api/v1/days-off",
        json={"start": "2026-07-14", "end": "2026-07-16"},
    )
    assert first.status_code == 200, first.text
    assert first.json() == {"days_off": ["2026-07-14", "2026-07-15", "2026-07-16"]}

    overlapping = await client.put(
        "/api/v1/days-off",
        json={"start": "2026-07-15", "end": "2026-07-17"},
    )
    assert overlapping.status_code == 200, overlapping.text
    assert overlapping.json() == {"days_off": ["2026-07-15", "2026-07-16", "2026-07-17"]}
    listed = await client.get("/api/v1/days-off?start=2026-07-13&end=2026-07-17")
    assert listed.json() == {
        "days_off": [
            "2026-07-14",
            "2026-07-15",
            "2026-07-16",
            "2026-07-17",
        ]
    }

    recorded = await client.put(
        "/api/v1/entries/2026-07-15",
        json={
            "check_in": "08:00",
            "check_out": "10:00",
            "breaks": [],
            "notes": "Vacation support",
        },
    )
    assert recorded.status_code == 200, recorded.text
    assert recorded.json()["is_day_off"] is True
    assert recorded.json()["exact_minutes"] == 120

    statistics = (await client.get("/api/v1/statistics?period=week&anchor=2026-07-15")).json()
    assert statistics["summary"]["expected_workdays"] == 1
    assert statistics["summary"]["day_off_workdays"] == 4
    assert statistics["summary"]["target_minutes"] == 480
    worked_day_off = statistics["days"][2]
    assert worked_day_off["is_day_off"] is True
    assert worked_day_off["expected_minutes"] == 0
    assert worked_day_off["balance_minutes"] == 120

    exported = await client.get("/api/v1/statistics/export.csv?period=week&anchor=2026-07-15")
    assert "2026-07-15,Wednesday,Day off,2.00,2.00,0.00,2.00,Vacation support" in exported.text

    cleared = await client.delete("/api/v1/days-off?start=2026-07-15&end=2026-07-16")
    assert cleared.status_code == 204
    assert (await client.get("/api/v1/days-off?start=2026-07-13&end=2026-07-17")).json() == {
        "days_off": ["2026-07-14", "2026-07-17"]
    }
    preserved = (await client.get("/api/v1/entries/2026-07-15")).json()
    assert preserved["saved"] is True
    assert preserved["is_day_off"] is False
    assert preserved["exact_minutes"] == 120
    assert (
        await client.delete("/api/v1/days-off?start=2026-07-15&end=2026-07-16")
    ).status_code == 204


@pytest.mark.asyncio
async def test_day_off_range_validation(client):
    assert (await client.get("/api/v1/days-off?start=2026-07-20&end=2026-07-01")).status_code == 422
    assert (
        await client.put(
            "/api/v1/days-off",
            json={"start": "2026-07-20", "end": "2026-07-01"},
        )
    ).status_code == 422
    assert (
        await client.put(
            "/api/v1/days-off",
            json={"start": "2024-01-01", "end": "2027-01-01"},
        )
    ).status_code == 422
    assert (
        await client.delete("/api/v1/days-off?start=2024-01-01&end=2027-01-01")
    ).status_code == 422
    maximum_date = await client.put(
        "/api/v1/days-off",
        json={"start": "9999-12-31", "end": "9999-12-31"},
    )
    assert maximum_date.status_code == 200, maximum_date.text
    assert maximum_date.json() == {"days_off": ["9999-12-31"]}


@pytest.mark.asyncio
async def test_day_off_csv_keeps_overlapping_calendar_labels(client):
    for day in ("2026-07-18", "2026-12-25"):
        response = await client.put(
            "/api/v1/days-off",
            json={"start": day, "end": day},
        )
        assert response.status_code == 200, response.text

    weekend = await client.get(
        "/api/v1/statistics/export.csv" "?period=custom&start=2026-07-18&end=2026-07-18"
    )
    assert "2026-07-18,Saturday,Day off; Weekend" in weekend.text

    holiday = await client.get(
        "/api/v1/statistics/export.csv" "?period=custom&start=2026-12-25&end=2026-12-25"
    )
    assert "2026-12-25,Friday,Day off; Christmas Day" in holiday.text


@pytest.mark.asyncio
async def test_in_progress_actions_and_validation(client):
    work_date = date.today().isoformat()
    assert (await client.post(f"/api/v1/entries/{work_date}/check-out")).status_code == 409
    checked_in = await client.post(f"/api/v1/entries/{work_date}/check-in")
    assert checked_in.status_code == 200
    assert checked_in.json()["status"] == "in_progress"
    assert (await client.post(f"/api/v1/entries/{work_date}/check-in")).status_code == 200

    invalid = await client.put(
        "/api/v1/entries/2026-07-18",
        json={"check_in": "10:00", "check_out": "09:00", "breaks": [], "notes": ""},
    )
    assert invalid.status_code == 422
    assert (await client.get("/api/v1/entries?start=2026-07-20&end=2026-07-01")).status_code == 422
    assert (await client.get("/api/v1/entries?start=2024-01-01&end=2027-01-01")).status_code == 422
    assert (await client.get("/api/v1/statistics?period=custom")).status_code == 422
    assert (
        await client.get("/api/v1/statistics?period=custom&start=2027-01-01&end=2026-01-01")
    ).status_code == 422


@pytest.mark.asyncio
async def test_check_in_now_overwrites_an_existing_time(client, monkeypatch):
    work_date = "2026-08-09"
    await client.put(
        f"/api/v1/entries/{work_date}",
        json={
            "check_in": "05:54",
            "check_out": "17:30",
            "breaks": [{"mode": "duration", "duration_minutes": 30}],
        },
    )

    class FixedDateTime(datetime):
        @classmethod
        def now(cls, timezone=None):
            return cls(2026, 8, 9, 8, 55, tzinfo=timezone)

    monkeypatch.setattr("app.api.v1.routes.datetime", FixedDateTime)
    response = await client.post(f"/api/v1/entries/{work_date}/check-in")

    assert response.status_code == 200
    assert response.json()["check_in"] == "08:55"
    assert response.json()["check_out"] == "17:30"
    assert response.json()["break_minutes"] == 30


@pytest.mark.asyncio
async def test_new_long_day_gets_default_break(client, monkeypatch):
    manual_date = "2026-08-10"
    manual = await client.put(
        f"/api/v1/entries/{manual_date}",
        json={"check_in": "08:00", "check_out": "14:01", "breaks": []},
    )
    assert manual.status_code == 200
    assert manual.json()["break_minutes"] == 30
    assert manual.json()["breaks"][0]["mode"] == "duration"
    assert manual.json()["breaks"][0]["duration_minutes"] == 30

    action_date = "2026-08-11"
    await client.put(
        f"/api/v1/entries/{action_date}",
        json={"check_in": "08:00", "check_out": None, "breaks": []},
    )

    class FixedDateTime(datetime):
        @classmethod
        def now(cls, timezone=None):
            return cls(2026, 8, 11, 15, 0, tzinfo=timezone)

    monkeypatch.setattr("app.api.v1.routes.datetime", FixedDateTime)
    action = await client.post(f"/api/v1/entries/{action_date}/check-out")
    assert action.status_code == 200
    assert action.json()["break_minutes"] == 30


@pytest.mark.asyncio
async def test_authentication_gates_web_and_api(unauthenticated_client):
    root = await unauthenticated_client.get("/", follow_redirects=False)
    assert root.status_code == 303
    assert root.headers["location"] == "/login"
    login = await unauthenticated_client.get("/login")
    assert login.status_code == 200
    assert "Sign in with passkey" in login.text
    assert "Create passkey" in login.text
    assert (await unauthenticated_client.get("/api/v1/preferences")).status_code == 401
    assert (
        await unauthenticated_client.get("/api/v1/days-off?start=2026-07-01&end=2026-07-01")
    ).status_code == 401
    asset = await unauthenticated_client.get("/api/v1/auth/assets/fastpasskey.js")
    assert asset.status_code == 200
    assert "navigator.credentials.create" in asset.text
    styles = await unauthenticated_client.get("/api/v1/auth/assets/fastpasskey.css")
    assert styles.status_code == 200
    assert "[hidden]" in styles.text
    assert (
        await unauthenticated_client.post("/api/v1/auth/passkey-add/unsupported/options")
    ).status_code == 404


@pytest.mark.asyncio
async def test_reopen_and_resume_preserve_breaks(client):
    url = "/api/v1/entries/2026-08-12"
    payload = {"check_in": "08:00", "check_out": "15:00", "breaks": [], "notes": "Preserve"}
    closed = await client.put(url, json=payload)
    assert closed.status_code == 200
    payload["breaks"] = closed.json()["breaks"]
    payload["check_out"] = None
    reopened = await client.put(url, json=payload)
    assert reopened.status_code == 200
    assert reopened.json()["break_minutes"] == 30
    assert reopened.json()["exact_minutes"] is None
    payload["breaks"].append({"mode": "range", "start": "15:00", "end": "16:00"})
    resumed = await client.put(url, json=payload)
    assert resumed.status_code == 200
    assert resumed.json()["break_minutes"] == 90
    payload["check_out"] = "17:00"
    finished = await client.put(url, json=payload)
    assert finished.status_code == 200
    assert finished.json()["exact_minutes"] == 450
    assert finished.json()["notes"] == "Preserve"


@pytest.mark.asyncio
@pytest.mark.parametrize(("checkout", "deduction"), [("12:59", 0), ("14:00", 0), ("14:01", 30)])
async def test_saved_default_break_uses_six_hour_boundary(client, checkout, deduction):
    response = await client.put(
        "/api/v1/entries/2026-08-14",
        json={"check_in": "08:00", "check_out": checkout, "breaks": []},
    )
    assert response.status_code == 200
    assert response.json()["break_minutes"] == deduction


@pytest.mark.asyncio
async def test_project_sessions_example_and_safe_legacy_edit(client):
    projects = []
    for name in ("Session X", "Session Y"):
        catalog = (await client.post("/api/v1/projects", json={"name": name})).json()
        projects.append(next(p["id"] for p in catalog["projects"] if p["name"] == name))
    x, y = projects
    sessions = [
        {"project_id": x, "start": 480, "end": 630},
        {"project_id": y, "start": 645, "end": 1140},
        {"project_id": x, "start": 1170, "end": 1200},
    ]
    url = "/api/v1/entries/2026-10-28"
    result = await client.put(url, json={"sessions": sessions})
    assert result.status_code == 200, result.text
    entry = result.json()
    assert entry["exact_minutes"] == entry["billable_minutes"] == 645
    assert entry["break_minutes"] == 30
    assert entry["project_bookings"] == [
        {"project_id": x, "minutes": 180},
        {"project_id": y, "minutes": 465},
    ]
    assert entry["check_in"] == "08:00" and entry["check_out"] == "20:00"
    assert (await client.get(url)).json()["sessions"] == entry["sessions"]
    stats = (await client.get("/api/v1/statistics?period=week&anchor=2026-10-28")).json()
    assert stats["summary"]["billable_minutes"] == 645
    assert stats["project_totals"] == entry["project_bookings"]
    assert (
        await client.put(url, json={"check_in": "08:00", "check_out": "20:00"})
    ).status_code == 409
    assert (await client.post(url + "/check-in")).status_code == 409
    assert (await client.post(url + "/check-out")).status_code == 409
    sessions[1]["end"] = 977  # 5h32: no automatic break
    changed = (await client.put(url, json={"sessions": sessions})).json()
    assert changed["break_minutes"] == 0
    sessions[1]["break_minutes"] = 20
    assert (await client.put(url, json={"sessions": sessions})).json()["break_minutes"] == 20
    sessions[1]["break_minutes"] = 0
    assert (await client.put(url, json={"sessions": sessions})).json()["break_minutes"] == 0


@pytest.mark.asyncio
async def test_overnight_switch_credits_repeated_project_on_start_date(client):
    for name in ("Client", "Design"):
        response = await client.post("/api/v1/projects", json={"name": name})
        assert response.status_code == 201
    ids = {p["name"]: p["id"] for p in response.json()["projects"]}
    sessions = [
        {"project_id": ids["Design"], "start": 1380, "end": 1410},
        {"project_id": ids["Client"], "start": 1410, "end": 1453},
        {"project_id": ids["Design"], "start": 1453, "end": 1471},
    ]
    url = "/api/v1/entries/2026-10-31"
    saved = await client.put(url, json={"sessions": sessions})
    assert saved.status_code == 200, saved.text
    entry = (await client.get(url)).json()
    assert entry["check_in"] == "23:00" and entry["check_out"] == "00:31"
    assert entry["check_out_next_day"]
    assert entry["exact_minutes"] == 91 and entry["billable_minutes"] == 105
    for month, expected in (("10", {ids["Client"]: 43, ids["Design"]: 62}), ("11", {})):
        stats = await client.get(f"/api/v1/statistics?period=month&anchor=2026-{month}-01")
        totals = stats.json()["project_totals"]
        assert {item["project_id"]: item["minutes"] for item in totals} == expected


@pytest.mark.asyncio
async def test_undo_session_conversion_requires_complete_snapshot_and_revision(client):
    url = "/api/v1/entries/2026-10-30"
    original = {
        "sessions": None,
        "check_in": "08:21",
        "check_out": None,
        "check_out_next_day": False,
        "breaks": [{"mode": "duration", "duration_minutes": 10}],
        "notes": "Original",
        "default_project_id": None,
        "project_allocations": [],
    }
    initial = (await client.put(url, json=original)).json()
    switched = (
        await client.put(url, json={"sessions": [{"start": 501, "end": 615}, {"start": 615}]})
    ).json()
    stale = {"If-Match": initial["revision"]}
    current = {"If-Match": switched["revision"]}
    restore = url + "?restore_snapshot=true"
    assert (await client.put(url, headers=current, json=original)).status_code == 409
    assert (await client.put(restore, json=original)).status_code == 409
    assert (await client.put(restore, headers=stale, json=original)).status_code == 409
    partial = await client.put(restore, headers=current, json={"sessions": None})
    assert partial.status_code == 409
    assert (await client.delete(url, headers=stale)).status_code == 409
    assert (await client.get(url)).json() == switched
    restored = await client.put(restore, headers=current, json=original)
    assert restored.status_code == 200
    day = restored.json()
    assert day.get("sessions") is None
    assert day["notes"] == "Original" and day["break_minutes"] == 10
    assert day["check_in"] == "08:21" and day["check_out"] is None
    assert (await client.delete(url, headers={"If-Match": day["revision"]})).status_code == 204


@pytest.mark.asyncio
async def test_session_validation_and_revision(client):
    url = "/api/v1/entries/2026-10-29"
    for sessions in (
        [{"start": 480, "end": 600}, {"start": 590, "end": 620}],
        [{"start": 480}, {"start": 600}],
        [{"start": 480, "end": 480}],
        [{"start": 480, "end": 500, "break_minutes": 20}],
        [{"start": -1, "end": 100}],
        [{"start": 480, "end": 500, "project_id": 999999}],
    ):
        assert (await client.put(url, json={"sessions": sessions})).status_code in (404, 422)
    sessions = [{"start": 1380, "end": 1500}, {"start": 1530}]
    entry = (await client.put(url, json={"sessions": sessions})).json()
    assert entry["status"] == "in_progress"
    assert entry["exact_minutes"] == 120
    assert (
        await client.put(url, json={"sessions": []}, headers={"If-Match": "stale"})
    ).status_code == 409
    assert (
        await client.put(url, json={"sessions": []}, headers={"If-Match": entry["revision"]})
    ).json()["status"] == "empty"


def test_session_rounding_and_six_hour_boundary():
    from app.services.work_sessions import session_totals

    for span, deduction in [(332, 0), (360, 0), (361, 30)]:
        assert session_totals([{"start": 480, "end": 480 + span}], 15)["break_minutes"] == deduction
    result = session_totals(
        [
            {"start": 480, "end": 481, "project_id": 1},
            {"start": 500, "end": 501, "project_id": 2},
            {"start": 520, "end": None, "project_id": 3},
        ],
        15,
    )
    assert result["billable_minutes"] == 15
    assert result["project_bookings"] == [
        {"project_id": 1, "minutes": 1},
        {"project_id": 2, "minutes": 14},
    ]
