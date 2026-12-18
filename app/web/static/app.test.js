import assert from "node:assert/strict";
import fs from "node:fs/promises";
import test from "node:test";

import {
  monthForecast,
  calculateDraft,
  calculateSessions,
  projectTimeBreakdown,
  prependSession,
  sessionAction,
  projectEntry,
  projectStatistics,
  dayProgress,
  formatDuration,
  localISODate,
  needsDefaultBreak,
  parseClock,
  roundUp,
  shiftDate,
  validateDateRange,
} from "./app.js";


test("parseClock supports the calculator formats", () => {
  assert.equal(parseClock(""), null);
  assert.equal(parseClock("8"), 480);
  assert.equal(parseClock("08:30"), 510);
  assert.equal(parseClock("8,5"), 510);
  assert.throws(() => parseClock("24:00"), /between/);
  assert.throws(() => parseClock("abc"), /Use a time/);
  assert.throws(() => parseClock("24"), /between/);
});

test("duration helpers preserve signs and rounding", () => {
  assert.equal(roundUp(481, 15), 495);
  assert.equal(roundUp(481, 1), 481);
  assert.equal(formatDuration(null), "—");
  assert.equal(formatDuration(485), "8 h 05 min");
  assert.equal(formatDuration(-90, { signed: true, decimal: true }), "−1.50 h");
  assert.equal(formatDuration(90, { signed: true, decimal: true }), "+1.50 h");
  assert.match(localISODate(new Date(2026, 6, 18, 12)), /^2026-07-18$/);
});

test("project breakdown assigns day rounding and the remaining booked time", () => {
  assert.deepEqual(projectTimeBreakdown({
    sessions: [
      { project_id: 3, start: 480, end: 630, break_minutes: null },
      { project_id: 7, start: 645, end: 700, break_minutes: null },
    ],
  }, 210), [
    { project_id: 3, minutes: 150 },
    { project_id: 7, minutes: 60 },
  ]);
  assert.deepEqual(projectTimeBreakdown({
    sessions: null,
    project_allocations: [{ project_id: 7, minutes: 120 }],
    default_project_id: 3,
  }, 255), [
    { project_id: 7, minutes: 120 },
    { project_id: 3, minutes: 135 },
  ]);
  assert.deepEqual(projectTimeBreakdown({
    sessions: null,
    project_allocations: [],
    default_project_id: null,
  }, 45), [{ project_id: null, minutes: 45 }]);
});

test("calculateDraft handles breaks, rounding, overnight ranges, and incomplete days", () => {
  assert.deepEqual(calculateDraft({ checkIn: "", checkOut: "", nextDay: false, breaks: [], rounding: 15 }), {
    exact: null, billable: null, breakMinutes: 0,
  });
  assert.deepEqual(calculateDraft({
    checkIn: "8", checkOut: "17:10", nextDay: false, rounding: 15,
    breaks: [
      { mode: "duration", duration_minutes: 15 },
      { mode: "range", start: "12", end: "12:30" },
    ],
  }), { exact: 505, billable: 510, breakMinutes: 45 });
  assert.deepEqual(calculateDraft({
    checkIn: "22", checkOut: "2", nextDay: true, rounding: 1,
    breaks: [{ mode: "range", start: "23:45", end: "0:15" }],
  }), { exact: 210, billable: 210, breakMinutes: 30 });
  assert.throws(() => calculateDraft({ checkIn: "10", checkOut: "9", nextDay: false, breaks: [], rounding: 15 }), /later/);
  assert.throws(() => calculateDraft({ checkIn: "8", checkOut: "9", nextDay: false, breaks: [{ mode: "duration", duration_minutes: 0 }], rounding: 15 }), /positive/);
  assert.throws(() => calculateDraft({ checkIn: "8", checkOut: "9", nextDay: false, breaks: [{ mode: "range", start: "", end: "8:30" }], rounding: 15 }), /need a start/);
  assert.throws(() => calculateDraft({ checkIn: "8", checkOut: "9", nextDay: false, breaks: [{ mode: "range", start: "8:30", end: "8:30" }], rounding: 15 }), /later/);
  assert.throws(() => calculateDraft({ checkIn: "8", checkOut: "9", nextDay: false, breaks: [{ mode: "duration", duration_minutes: 60 }], rounding: 15 }), /shorter/);
});

test("new long days get a default break", () => {
  assert.equal(needsDefaultBreak({
    checkIn: "8", checkOut: "12:30", nextDay: false, breaks: [], saved: false,
  }), false);
  assert.equal(needsDefaultBreak({
    checkIn: "8", checkOut: "14:01", nextDay: false, breaks: [], saved: false,
  }), true);
  assert.equal(needsDefaultBreak({
    checkIn: "22", checkOut: "04:01", nextDay: true, breaks: [], saved: false,
  }), true);
  assert.equal(needsDefaultBreak({
    checkIn: "8", checkOut: "17", nextDay: false,
    breaks: [{ mode: "duration", duration_minutes: 15 }], saved: false,
  }), false);
  assert.equal(needsDefaultBreak({
    checkIn: "8", checkOut: "17", nextDay: false, breaks: [], saved: true,
  }), false);
});

test("clock fields use native time controls", async () => {
  const template = await fs.readFile(new URL("../templates/index.html", import.meta.url), "utf8");
  const script = await fs.readFile(new URL("./app.js", import.meta.url), "utf8");
  assert.match(template, /id="checkIn" type="time" step="60"/);
  assert.match(template, /id="checkOut" type="time" step="60"/);
  assert.match(script, /class="break-start" type="time" step="60"/);
  assert.match(script, /class="break-end" type="time" step="60"/);
});

test("validateDateRange accepts one or multiple dates and rejects invalid ranges", () => {
  assert.deepEqual(validateDateRange("2026-07-18", "2026-07-18"), {
    start: "2026-07-18",
    end: "2026-07-18",
    dayCount: 1,
  });
  assert.deepEqual(validateDateRange(" 2026-07-18 ", "2026-07-20"), {
    start: "2026-07-18",
    end: "2026-07-20",
    dayCount: 3,
  });
  assert.throws(() => validateDateRange("", "2026-07-20"), /both a start and end/);
  assert.throws(() => validateDateRange("2026-02-30", "2026-03-02"), /valid calendar/);
  assert.throws(() => validateDateRange("2026-07-20", "2026-07-18"), /on or after/);
});

test("date navigation shifts full weeks across month and year boundaries", () => {
  assert.equal(shiftDate("2026-10-12", -7), "2026-10-05");
  assert.equal(shiftDate("2026-12-29", 7), "2027-01-05");
});

test("live sign-off applies default breaks, rounding and date guards without mutation", () => {
  const entry = { date: "2026-10-12", check_in: "08:00", check_out: null, breaks: [] };
  const now = clock => ({ date: entry.date, clock });
  assert.deepEqual(projectEntry(entry, now("08:00")), { exact: 0, billable: 0, breakMinutes: 0 });
  assert.equal(projectEntry(entry, now("12:30")).exact, 270);
  assert.equal(projectEntry(entry, now("12:59")).breakMinutes, 0);
  assert.equal(projectEntry(entry, now("14:00")).exact, 360);
  assert.deepEqual(projectEntry(entry, now("14:01")), { exact: 331, billable: 345, breakMinutes: 30 });
  assert.equal(projectEntry(entry, now("16:31"), 1).billable, 481);
  assert.equal(projectEntry(entry, now("07:59")), null);
  assert.equal(projectEntry(entry, { date: "2026-10-13", clock: "09:00" }), null);
  assert.equal(projectEntry({ ...entry, check_out: "17:00" }, now("18:00")), null);
  assert.equal(projectEntry({ ...entry, breaks: [{ mode: "duration", duration_minutes: 45 }] }, now("16:00")).exact, 435);
  assert.equal(entry.check_out, null);
  assert.deepEqual(entry.breaks, []);
  assert.equal(dayProgress(480).percent, 100);
  assert.equal(dayProgress(600).percent, 100);
  assert.equal(dayProgress(240).percent, 50);
  assert.notEqual(dayProgress(240).color, dayProgress(480).color);
});

test("live statistics replace day contribution without double counting or completing day", () => {
  const data = { summary: { exact_minutes: 480, billable_minutes: 480, balance_minutes: -1920, target_minutes: 2400, completed_days: 1 }, days: [{ date: "2026-10-12", exact_minutes: 0, billable_minutes: 0, balance_minutes: -480 }], weeks: [{ week_start: "2026-10-12", exact_minutes: 480, billable_minutes: 480 }] };
  const entry = { date: "2026-10-12" };
  const estimate = { exact: 241, billable: 255 };
  const result = projectStatistics(data, entry, estimate);
  assert.equal(result.summary.exact_minutes, 721);
  assert.equal(result.summary.billable_minutes, 735);
  assert.equal(result.summary.balance_minutes, -1665);
  assert.equal(result.summary.completed_days, 1);
  assert.equal(result.weeks[0].exact_minutes, 721);
  assert.equal(result.days[0].status, "in_progress");
  assert.deepEqual(projectStatistics(result, entry, estimate), result);
  assert.equal(data.summary.exact_minutes, 480);
  assert.equal(projectStatistics(data, { date: "2025-01-01" }, estimate), data);
});

test("tracker updates live estimates every minute without saving checkout", async () => {
  const { JSDOM } = await import("jsdom");
  const html = await fs.readFile(new URL("../templates/index.html", import.meta.url), "utf8");
  const dom = new JSDOM(html, { url: "https://tracy.example" });
  const originals = Object.fromEntries(["document", "location", "fetch", "Date", "setInterval"].map(key => [key, globalThis[key]]));
  let now = "2026-10-12T14:01:00Z";
  let tick;
  const requests = [];
  const entry = { date: "2026-10-12", saved: true, check_in: "08:00", check_out: null, breaks: [], status: "in_progress" };
  const stats = { start: "2026-10-01", end: "2026-10-31", weeks: [], summary: { exact_minutes: 0, billable_minutes: 0, target_minutes: 2400, balance_minutes: -2400, completion_percent: 0 }, days: [{ date: entry.date, is_workday: true, status: "in_progress", exact_minutes: 0, billable_minutes: 0, balance_minutes: -480 }] };
  try {
    globalThis.document = dom.window.document;
    globalThis.location = dom.window.location;
    globalThis.Date = class extends originals.Date {
      constructor(...args) { super(...(args.length ? args : [now])); }
    };
    globalThis.setInterval = callback => { tick = callback; };
    globalThis.fetch = async (url, options) => {
      requests.push({ url, options });
      const data = url.endsWith("/meta") ? { timezone: "UTC", federal_states: {} }
        : url.endsWith("/projects") ? { projects: [], default_project_id: null }
        : url.endsWith("/preferences") ? { rounding_minutes: 15 }
        : url.includes("/statistics?") ? stats : entry;
      return { ok: true, json: async () => structuredClone(data) };
    };
    await import(`./app.js?ui-test=${originals.Date.now()}`);
    for (let i = 0; i < 100 && !tick; i++) await new Promise(resolve => setImmediate(resolve));
    assert.equal(typeof tick, "function");
    const element = id => document.getElementById(id);
    assert.equal(element("billableHours").textContent, "5.75");
    assert.equal(element("weekTotal").textContent, "5.75 h / 40.00 h");
    assert.equal(element("weekBalance").textContent, "−34.25 h");
    assert.ok(Math.abs(parseFloat(element("weekProgress").style.width) - 14.375) < 0.000001);
    assert.equal(element("recentDays").querySelector("strong").textContent, "5.75 h");
    assert.equal(element("breakDeduction").textContent, "0 h 30 min breaks deducted");
    assert.equal(element("checkOut").value, "");
    assert.equal(element("breakList").children.length, 0);
    assert.equal(element("estimateLabel").hidden, false);
    now = "2026-10-12T16:30:00Z";
    tick();
    assert.equal(element("billableHours").textContent, "8.00");
    assert.equal(element("weekTotal").textContent, "8.00 h / 40.00 h");
    assert.equal(element("dayProgressTrack").getAttribute("aria-valuenow"), "100");
    assert.equal(element("dayProgress").style.width, "100%");
    assert.equal(element("dayProgress").style.backgroundImage, "none");
    assert.equal(element("checkOut").value, "");
    assert.ok(requests.every(request => !request.options.method));
    assert.equal(requests.filter(request => request.url.includes("/entries/")).length, 1);
    element("previousDay").click();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(element("workDate").value, "2026-10-11");
    assert.equal(element("goToToday").hidden, false);
    element("goToToday").click();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(element("workDate").value, "2026-10-12");
    assert.equal(element("goToToday").hidden, true);
    element("previousWeek").click();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(element("workDate").value, "2026-10-05");
    assert.equal(element("goToToday").hidden, false);
    element("nextWeek").click();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(element("workDate").value, "2026-10-12");
    assert.equal(element("goToToday").hidden, true);
    document.querySelector('[data-period="month"]').click();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(element("monthForecast").hidden, false);
    assert.equal(element("forecastTotal").textContent, "8.00 h");
    assert.equal(element("forecastBalance").textContent, "32 h 00 min under target");
    document.querySelector('[data-period="year"]').click();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(element("monthForecast").hidden, true);

  } finally {
    for (const [key, value] of Object.entries(originals)) {
      if (value === undefined) delete globalThis[key]; else globalThis[key] = value;
    }
    dom.window.close();
  }
});

test("web project bookings preserve defaults and automatic breaks disappear on shorter days", async () => {
  const { JSDOM } = await import("jsdom");
  const html = await fs.readFile(new URL("../templates/index.html", import.meta.url), "utf8");
  const dom = new JSDOM(html, { url: "https://tracy.example" });
  const keys = ["document", "location", "fetch", "setInterval"];
  const originals = Object.fromEntries(keys.map(key => [key, globalThis[key]]));
  let tick, saved;
  const entry = { date: "2026-10-22", saved: false, check_in: "08:44", check_out: "17:00", breaks: [], status: "complete" };
  const projects = { projects: [{ id: 1, name: "X", archived: false }, { id: 2, name: "Y", archived: false }, { id: 3, name: "Old", archived: true }], default_project_id: 1 };
  const stats = { summary: { billable_minutes: 0, exact_minutes: 0, target_minutes: 2400 }, days: [] };
  try {
    globalThis.document = dom.window.document;
    globalThis.location = dom.window.location;
    globalThis.setInterval = fn => { tick = fn; };
    globalThis.fetch = async (url, options) => {
      let data;
      if (url.endsWith("/meta")) data = { timezone: "UTC", federal_states: {} };
      else if (url.endsWith("/preferences")) data = { rounding_minutes: 15 };
      else if (url.endsWith("/projects")) data = projects;
      else if (url.includes("/statistics?")) data = stats;
      else if (options.method === "PUT") { saved = JSON.parse(options.body); data = { ...entry, ...saved, saved: true }; }
      else data = entry;
      return { ok: true, json: async () => structuredClone(data) };
    };
    await import(`./app.js?projects=${Date.now()}`);
    for (let i = 0; i < 100 && !tick; i++) await new Promise(resolve => setImmediate(resolve));
    assert.equal(typeof tick, "function");
    const el = id => document.getElementById(id);
    assert.equal(el("dayProject").value, "1");
    assert.ok(!el("dayProject").textContent.includes("Old"));
    assert.equal(el("breakList").children.length, 1);
    el("checkOut").value = "14:16";
    el("checkOut").dispatchEvent(new dom.window.Event("input"));
    assert.equal(el("breakList").children.length, 0);
    assert.equal(el("billableHours").textContent, "5.75");
    el("addBooking").click();
    const row = el("bookingList").firstChild;
    row.querySelector("select").value = "2";
    row.querySelector("select").dispatchEvent(new dom.window.Event("input", { bubbles: true }));
    assert.equal(row.querySelector("input").value, "2");
    assert.match(el("bookingSummary").textContent, /3 h 45 min to X/);
    el("saveEntry").click();
    for (let i = 0; i < 30 && !saved; i++) await new Promise(resolve => setImmediate(resolve));
    assert.equal(saved.default_project_id, 1);
    assert.deepEqual(saved.project_allocations, [{ project_id: 2, minutes: 120 }]);
    assert.deepEqual(saved.breaks, []);
    await new Promise(resolve => setImmediate(resolve));
  } finally {
    for (const [key, value] of Object.entries(originals)) {
      if (value === undefined) delete globalThis[key]; else globalThis[key] = value;
    }
    dom.window.close();
  }
});


test("project sessions preserve repeated projects, exclude gaps and deduct only long-session breaks", () => {
  let entry = { sessions: [], breaks: [] };
  for (const [action, minute, project] of [["check-in",480,1],["check-out",630,1],["check-in",645,2],["check-out",1140,2],["check-in",1170,1],["check-out",1200,1]]) {
    entry.sessions = sessionAction(entry, action, minute, project);
  }
  assert.deepEqual(calculateSessions(entry.sessions), {exact:645,billable:645,breakMinutes:30});
  entry.sessions[1].end = 977;
  assert.equal(calculateSessions(entry.sessions).breakMinutes,0);
  entry.sessions[1].break_minutes = 0;
  entry.sessions[1].end = 1140;
  assert.equal(calculateSessions(entry.sessions).breakMinutes,0);
  assert.throws(() => sessionAction(entry,"check-in",1199,1), /overlap/);
  entry.sessions = sessionAction(entry,"check-in",1230,2);
  assert.throws(() => sessionAction(entry,"check-in",1240,2), /Check out/);
  const projected = projectEntry({...entry,date:"2026-10-28"},{date:"2026-10-28",clock:"21:00"});
  assert.equal(projected.exact,705);
});

test("overnight switch rounds once and credits a repeated project", () => {
  const day = { sessions: [{ project_id: 1, start: 1410, end: null, break_minutes: null }] };
  day.sessions = prependSession(day, 30, 2);
  day.sessions = sessionAction(day, "switch", 1453, 2);
  day.sessions = sessionAction(day, "check-out", 1470, 2);
  assert.deepEqual(calculateSessions(day.sessions, 15), { exact: 90, billable: 90, breakMinutes: 0 });
  day.sessions = sessionAction(day, "check-out", 1471, 2);
  const totals = calculateSessions(day.sessions, 15);
  assert.deepEqual(totals, { exact: 91, billable: 105, breakMinutes: 0 });
  assert.deepEqual(projectTimeBreakdown(day, totals.billable), [
    { project_id: 2, minutes: 62 }, { project_id: 1, minutes: 43 },
  ]);
});

test("switch and check-in close the previous project at the same minute without mutating it", () => {
  const entry = { check_in: "08:21", default_project_id: 1, breaks: [{ mode: "duration", duration_minutes: 10 }] };
  const sessions = sessionAction(entry, "switch", 600, 2);
  assert.deepEqual(sessions, [
    { start: 501, end: 600, project_id: 1, break_minutes: 10 },
    { start: 600, end: null, project_id: 2, break_minutes: null },
  ]);
  assert.deepEqual(sessionAction(entry, "check-in", 600, 2), sessions);
  const resumed = sessionAction({ sessions }, "check-in", 615, 1);
  assert.equal(sessions[1].end, null);
  assert.equal(resumed[1].end, 615);
  assert.equal(resumed[2].start, 615);
  assert.equal(calculateSessions(resumed).exact, 104);
  assert.throws(() => sessionAction(entry, "switch", 501, 2), /follow/);
  assert.throws(() => sessionAction(entry, "switch", 485, 2), /follow/);
  assert.throws(() => sessionAction({ sessions: [] }, "switch", 600, 2), /Check in/);
  assert.throws(() => sessionAction({ ...entry, project_allocations: [{}] }, "switch", 600, 2), /manual/);
});


test("prepend inserts time before the day without shifting any later project", () => {
  const entry = { check_in: "08:21", default_project_id: 1, breaks: [] };
  const sessions = prependSession(entry, 30, 2);
  assert.deepEqual(sessions, [
    { start: 471, end: 501, project_id: 2, break_minutes: null },
    { start: 501, end: null, project_id: 1, break_minutes: null },
  ]);
  const switched = sessionAction({ sessions }, "switch", 601, 3);
  const earlier = prependSession({ sessions: switched }, 15, 1);
  assert.deepEqual(earlier.slice(1), switched);
  assert.equal(earlier[0].start, 456);
  assert.equal(earlier[0].end, 471);
  assert.equal(calculateSessions(earlier, 15, 621).exact, 165);
  assert.throws(() => prependSession(entry, 502, 2), /midnight/);
  assert.throws(() => prependSession(entry, -5, 2), /positive/);
  assert.throws(() => prependSession(entry, 1.5, 2), /whole/);
  assert.throws(() => prependSession({ sessions: [] }, 10, 2), /Check in/);
  assert.throws(() => prependSession({ sessions: Array.from({ length: 50 }, (_, i) =>
    ({ start: i + 10, end: i + 11 })) }, 10, 2), /50 sessions/);
});

test("web autosaves valid day edits and undo restores the previous saved entry", async (t) => {
  const { JSDOM } = await import("jsdom");
  const dom = new JSDOM(await fs.readFile(new URL("../templates/index.html", import.meta.url), "utf8"), { url: "https://tracy.example" });
  const keys = ["document", "location", "fetch", "Date", "setInterval"];
  const originals = Object.fromEntries(keys.map(key => [key, globalThis[key]]));
  let now = "2026-10-12T14:00:00Z";
  let writes = 0;
  let pendingSave;
  let rejectStale = false;
  let entry = {
    date: "2026-10-12", saved: false, revision: "missing", is_day_off: false,
    check_in: null, check_out: null, check_out_next_day: false, breaks: [],
    project_allocations: [], default_project_id: null, sessions: null,
    project_bookings: [], exact_minutes: null, billable_minutes: null, break_minutes: 0,
    status: "empty", notes: "",
  };
  const stats = {
    start: "2026-10-01", end: "2026-10-31", weeks: [], project_totals: [],
    summary: { exact_minutes: 0, billable_minutes: 0, target_minutes: 2400, balance_minutes: -2400,
      completed_days: 0, expected_workdays: 20, weekend_days: 8, holiday_workdays: 0, day_off_workdays: 0 },
    days: [{ date: entry.date, weekday: "Monday", is_workday: true, is_weekend: false,
      is_day_off: false, holiday: null, status: "empty", exact_minutes: 0,
      billable_minutes: 0, balance_minutes: -480 }],
  };
  try {
    globalThis.document = dom.window.document;
    globalThis.location = dom.window.location;
    globalThis.Date = class extends originals.Date {
      constructor(...args) { super(...(args.length ? args : [now])); }
    };
    globalThis.setInterval = () => {};
    globalThis.fetch = async (url, options = {}) => {
      if (url.endsWith("/meta")) return { ok: true, json: async () => ({ timezone: "UTC", federal_states: {} }) };
      if (url.endsWith("/projects")) return { ok: true, json: async () => ({ projects: [], default_project_id: null }) };
      if (url.endsWith("/preferences")) return { ok: true, json: async () => ({ federal_state: "DE", rounding_minutes: 15, daily_target_minutes: 480 }) };
      if (url.includes("/statistics?")) return { ok: true, json: async () => structuredClone(stats) };
      if (url.includes("/entries/") && options.method === "PUT") {
        assert.equal(options.headers["If-Match"], entry.revision);
        if (pendingSave) await pendingSave.promise;
        if (rejectStale) return { ok: false, status: 409, json: async () => ({ detail: "Stale revision" }) };
        entry = { ...entry, ...JSON.parse(options.body), saved: true, revision: `r${++writes}` };
        return { ok: true, json: async () => structuredClone(entry) };
      }
      if (url.includes("/entries/")) return { ok: true, json: async () => structuredClone(entry) };
      throw new Error(`Unexpected request: ${url}`);
    };
    await import(`./app.js?autosave-test=${originals.Date.now()}`);
    const el = id => document.getElementById(id);
    // Only the debounce uses a timer. The in-memory API settles in microtasks.
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const advance = async (ms = 0) => {
      t.mock.timers.tick(ms);
      await new Promise(resolve => setImmediate(resolve));
    };
    await advance();
    assert.equal(el("saveStatus").textContent, "Ready — changes save automatically");
    el("notes").value = "First note";
    el("notes").dispatchEvent(new dom.window.Event("input", { bubbles: true }));
    await advance(649);
    assert.equal(writes, 0);
    await advance(1);
    assert.equal(writes, 1);
    assert.equal(entry.notes, "First note");
    assert.equal(el("undoEntry").disabled, false, el("saveStatus").textContent);

    el("checkIn").value = "08:00";
    el("checkIn").dispatchEvent(new dom.window.Event("input", { bubbles: true }));
    await advance(650);
    assert.equal(writes, 2);
    assert.equal(entry.check_in, "08:00");

    el("undoEntry").click();
    await advance();
    assert.equal(writes, 3);
    assert.equal(entry.check_in, null);
    assert.equal(entry.notes, "First note");
    assert.equal(el("checkIn").value, "");
    assert.equal(el("undoEntry").disabled, true);
    assert.equal(el("saveStatus").textContent, "Last save undone");

    el("notes").value = "Another saved note";
    el("notes").dispatchEvent(new dom.window.Event("input", { bubbles: true }));
    await advance(650);
    assert.equal(writes, 4);
    assert.equal(entry.notes, "Another saved note");

    el("notes").value = "Unsaved note";
    el("notes").dispatchEvent(new dom.window.Event("input", { bubbles: true }));
    el("undoEntry").click();
    await advance(650);
    assert.equal(el("saveStatus").textContent, "Unsaved changes discarded");
    assert.equal(writes, 4);
    assert.equal(el("notes").value, "Another saved note");
    assert.equal(el("undoEntry").disabled, false, el("saveStatus").textContent);

    el("undoEntry").click();
    await advance();
    assert.equal(el("saveStatus").textContent, "Last save undone");
    assert.equal(writes, 5);
    assert.equal(el("notes").value, "First note");
    assert.equal(el("undoEntry").disabled, true);
    // Let the second debounce fire while the first write is blocked. The next
    // request must use the new revision and keep the latest text in the editor.
    const typeNote = value => {
      el("notes").value = value;
      el("notes").dispatchEvent(new dom.window.Event("input", { bubbles: true }));
    };
    pendingSave = Promise.withResolvers();
    typeNote("In flight");
    await advance(650);
    assert.equal(el("saveEntry").disabled, true);
    typeNote("Newer edit");
    await advance(650);
    assert.equal(writes, 5);
    pendingSave.resolve();
    pendingSave = null;
    await advance();
    assert.equal(entry.notes, "In flight");
    assert.equal(el("notes").value, "Newer edit");
    await advance();
    assert.equal(writes, 7);
    assert.equal(entry.notes, "Newer edit");

    rejectStale = true;
    typeNote("Preserve on conflict");
    el("previousWeek").click();
    await advance(650);
    assert.equal(writes, 7);
    assert.equal(el("workDate").value, entry.date);
    assert.equal(el("notes").value, "Preserve on conflict");
    assert.equal(el("saveStatus").textContent, "Save failed — your changes are still here");
  } finally {
    for (const [key, value] of Object.entries(originals)) {
      if (value === undefined) delete globalThis[key]; else globalThis[key] = value;
    }
    dom.window.close();
  }
});


test("session UI saves chosen project and time, renders editable sessions, and keeps revision headers", async () => {
  const { JSDOM } = await import("jsdom");
  const dom = new JSDOM(await fs.readFile(new URL("../templates/index.html", import.meta.url), "utf8"), {url:"https://tracy.example"});
  const keys = ["document","location","fetch","setInterval"];
  const originals = Object.fromEntries(keys.map(key => [key,globalThis[key]]));
  let tick, writes = 0;
  let entry = {date:"2026-10-28",revision:"r0",saved:false,check_in:null,check_out:null,breaks:[],status:"empty"};
  try {
    globalThis.document = dom.window.document;
    globalThis.location = dom.window.location;
    globalThis.setInterval = fn => {tick=fn;};
    dom.window.HTMLDialogElement.prototype.showModal = function() { this.open=true; };
    dom.window.HTMLDialogElement.prototype.close = function() { this.open=false; };
    globalThis.fetch = async (url,options) => {
      let data;
      if(url.endsWith("/meta")) data={timezone:"UTC",federal_states:{}};
      else if(url.endsWith("/preferences")) data={rounding_minutes:15};
      else if(url.endsWith("/projects")) data={projects:[{id:1,name:"X"},{id:2,name:"Y"},{id:3,name:"Archived",archived:true}],default_project_id:1};
      else if(url.includes("/statistics?")) data={summary:{billable_minutes:0,exact_minutes:0,target_minutes:2400},days:[]};
      else if(options.method === "PUT") {
        assert.equal(options.headers["Content-Type"],"application/json");
        assert.equal(options.headers["If-Match"],entry.revision);
        const draft=JSON.parse(options.body);
        const last=draft.sessions.at(-1);
        const clock = minute => `${String(Math.floor(minute/60)).padStart(2,"0")}:${String(minute%60).padStart(2,"0")}`;
        entry={...entry,...draft,saved:true,revision:`r${++writes}`,check_in:clock(draft.sessions[0].start),check_out:last.end == null ? null : clock(last.end),breaks:[],status:last.end == null ? "in_progress":"complete"};
        data=entry;
      } else data=entry;
      return {ok:true,json:async()=>structuredClone(data)};
    };
    await import(`./app.js?session-ui=${Date.now()}`);
    for(let i=0;i<100 && !tick;i++) await new Promise(resolve=>setImmediate(resolve));
    const el=id=>document.getElementById(id);
    for(const [action,time,project] of [["In","08:00","1"],["Out","10:30","1"],["In","10:45","2"],["Out","19:00","2"],["In","19:30","1"],["Out","20:00","1"]]) {
      el(`check${action}Options`).click();
      if (action === "Out") {
        assert.equal(el("sessionActionDialog").open, false);
        assert.equal(el("checkoutMenu").hidden, false);
        assert.equal(el("switchProject").hidden, false);
        el("checkoutAtTime").click();
        assert.equal(el("checkoutMenu").hidden, true);
      }
      assert.equal(el("sessionActionDialog").open,true);
      assert.ok(!el("sessionActionProject").textContent.includes("Archived"));
      el("sessionActionProject").value=project;
      el("sessionActionTime").value=time;
      el("sessionActionForm").dispatchEvent(new dom.window.Event("submit",{cancelable:true}));
      for(let i=0;i<30 && el("sessionActionDialog").open;i++) await new Promise(resolve=>setImmediate(resolve));
      assert.equal(el("sessionActionDialog").open,false);
    }
    assert.equal(writes,6);
    assert.equal(el("sessionList").children.length,3);
    assert.equal(el("billableHours").textContent,"10.75");
    assert.equal(el("sessionSection").hidden,false);
    assert.equal(el("checkIn").disabled,false);
    assert.equal(el("checkOut").disabled,false);
    const deduction=el("sessionList").children[1].querySelector(".session-break");
    deduction.value="0";
    deduction.dispatchEvent(new dom.window.Event("input",{bubbles:true}));
    assert.equal(el("billableHours").textContent,"11.25");
    el("saveEntry").click();
    await new Promise(resolve=>setImmediate(resolve));
    assert.equal(entry.sessions[1].break_minutes,0);
    el("checkIn").value="07:45";
    el("checkIn").dispatchEvent(new dom.window.Event("input",{bubbles:true}));
    el("checkOut").value="20:15";
    el("checkOut").dispatchEvent(new dom.window.Event("input",{bubbles:true}));
    el("saveEntry").click();
    await new Promise(resolve=>setImmediate(resolve));
    assert.equal(entry.sessions[0].start,465);
    assert.equal(entry.sessions.at(-1).end,1215);
    assert.equal(entry.sessions[1].start,645);
    el("addSession").click();
    assert.equal(el("sessionList").children.length,4);
    const added = el("sessionList").lastElementChild;
    assert.equal(added.querySelector("select").value,"2");
    assert.equal(added.querySelector(".session-start").value,"20:15");
    assert.equal(added.querySelector(".session-end").value,"");
    assert.equal(el("addSession").disabled,true);
    added.querySelector(".session-end").value="20:45";
    added.querySelector(".session-end").dispatchEvent(new dom.window.Event("input",{bubbles:true}));
    assert.equal(el("addSession").disabled,false);
    el("saveEntry").click();
    for(let i=0;i<30 && (writes<9 || el("saveEntry").disabled);i++) await new Promise(resolve=>setImmediate(resolve));
    assert.equal(writes,9);
    assert.equal(el("saveEntry").disabled,false);
    assert.deepEqual(entry.sessions.at(-1),{project_id:2,start:1215,end:1245,break_minutes:null});

    el("checkOutOptions").click();
    assert.equal(el("switchProject").hidden, true);
    el("prependTime").click();
    assert.equal(el("prependMinutes").value, "30");
    assert.equal(el("sessionActionProject").value, "2");
    assert.equal(el("prependPreview").textContent, "07:15 – 07:45");
    el("prependMinutes").value = "999";
    el("prependMinutes").dispatchEvent(new dom.window.Event("input"));
    assert.equal(el("confirmSessionAction").disabled, true);
    el("prependMinutes").value = "20";
    el("prependMinutes").dispatchEvent(new dom.window.Event("input"));
    assert.equal(el("confirmSessionAction").disabled, false);
    el("sessionActionForm").dispatchEvent(new dom.window.Event("submit", { cancelable: true }));
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(entry.sessions[0], { project_id: 2, start: 445, end: 465, break_minutes: null });
    assert.equal(el("checkIn").value, "07:25");
    assert.equal(el("checkOut").value, "20:45");
  } finally {
    for(const [key,value] of Object.entries(originals)) { if(value===undefined) delete globalThis[key]; else globalThis[key]=value; }
    dom.window.close();
  }
});


test("month forecast fills only remaining unfinished workdays and retains overtime", () => {
  const day = (date, billable_minutes = 0, status = "empty", is_workday = true) =>
    ({ date, billable_minutes, status, is_workday });
  const data = { summary: { billable_minutes: 900, target_minutes: 2400 }, days: [
    day("2026-10-01"), // Past missing day remains missing.
    day("2026-10-26", 300, "in_progress"),
    day("2026-10-27", 600, "complete"),
    day("2026-10-28"),
    day("2026-10-29", 0, "empty", false), // Vacation or holiday.
    day("2026-10-31", 0, "empty", false), // Weekend.
  ] };
  assert.deepEqual(monthForecast(data, "2026-10-26"), {
    billableMinutes: 1560, balanceMinutes: -840, remainingDays: 2,
  });
  assert.deepEqual(monthForecast(data, "2026-11-01"), {
    billableMinutes: 900, balanceMinutes: -1500, remainingDays: 0,
  });
  data.days[1].billable_minutes = 540;
  data.summary.billable_minutes = 1140;
  assert.equal(monthForecast(data, "2026-10-26").billableMinutes, 1620);
  data.days[1].status = "complete";
  data.days[1].billable_minutes = 240;
  data.summary.billable_minutes = 840;
  assert.equal(monthForecast(data, "2026-10-26").billableMinutes, 1320);
});

test("checkout corrects an existing session without losing its check-in", () => {
  const entry = {sessions: [{start: 503, end: 553, project_id: 1, break_minutes: null}]};
  const sessions = sessionAction(entry, "check-out", 795, 1);
  assert.equal(sessions[0].start, 503);
  assert.equal(sessions[0].end, 795);
  assert.equal(calculateSessions(sessions).exact, 292);
  assert.equal(entry.sessions[0].end, 553);
  assert.throws(() => sessionAction(entry, "check-out", 502, 1));
});
