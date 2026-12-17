import Foundation
import Testing

@testable import TracyCore

@Test func entryValidation() {
    #expect(EntryPayload(checkOut: "17:00").validationMessage != nil)
    #expect(EntryPayload(checkIn: "09:00", checkOut: "08:00").validationMessage != nil)
    #expect(EntryPayload(checkIn: "22:00", checkOut: "06:00", checkOutNextDay: true).validationMessage == nil)
    #expect(
        EntryPayload(checkIn: "08:00", checkOut: "09:00", breaks: [.init(durationMinutes: 60)])
            .validationMessage != nil)
    #expect(EntryPayload(checkIn: "08:00", breaks: [.init()]).validationMessage == nil)
    #expect(
        EntryPayload(
            checkIn: "22:00", checkOut: "06:00", checkOutNextDay: true,
            breaks: [.init(mode: "range", durationMinutes: nil, start: "23:45", end: "00:15")]
        ).validationMessage == nil)
    #expect(EntryPayload(notes: String(repeating: "a", count: 2001)).validationMessage != nil)
}

@Test func serverAddressAndClock() throws {
    #expect(try ServerAddress.parse(" https://tracy.example/ ").host == "tracy.example")
    for invalid in [
        "http://tracy.example", "https://user:password@tracy.example", "https://tracy.example/path",
        "https://tracy.example?token=secret", "https://tracy.example/#fragment",
    ] {
        #expect(throws: TracyError.self) { try ServerAddress.parse(invalid) }
    }
    let now = ISO8601DateFormatter().date(from: "2026-09-29T23:30:00Z")!
    #expect(Clock.day(now, timezone: "Europe/Berlin") == "2026-09-30")
    #expect(Clock.day(now, timezone: "America/New_York") == "2026-09-29")
    #expect(Clock.duration(-90) == "−1h 30m")
    #expect(Clock.minutes("24:00") == nil)
}

@Test func calendarReviewUsesServerRules() throws {
    func day(date: String = "2026-09-28", status: String = "empty", expected: Int = 480, off: Bool = false)
        throws -> DaySummary
    {
        let data = try JSONSerialization.data(withJSONObject: [
            "date": date, "weekday": "Monday", "is_weekend": false,
            "is_day_off": off, "is_workday": !off, "expected_minutes": expected,
            "exact_minutes": status == "complete" ? 480 : 0, "billable_minutes": status == "complete" ? 480 : 0,
            "balance_minutes": -expected,
            "status": status, "notes": "",
        ])
        return try TracyAPI.decoder.decode(DaySummary.self, from: data)
    }
    #expect(try day().needsAttention(today: "2026-09-30"))
    #expect(try !day(status: "complete").needsAttention(today: "2026-09-30"))
    #expect(try day(status: "complete", expected: 600).needsAttention(today: "2026-09-30"))
    #expect(try day(status: "complete", expected: 600).label(today: "2026-09-30") == "Below target by 2h 0m")
    #expect(try !day(expected: 0, off: true).needsAttention(today: "2026-09-30"))
    #expect(try day(status: "in_progress", expected: 0, off: true).needsAttention(today: "2026-09-30"))
    #expect(try !day(date: "2026-09-30").needsAttention(today: "2026-09-30"))
}

@MainActor
private func journal() throws -> (OfflineJournal, URL) {
    let file = FileManager.default.temporaryDirectory.appending(path: "tracy-tests-\(UUID()).json")
    return (try OfflineJournal(file: file), file)
}

@Test @MainActor func offlineJournalSurvivesRestartAndPreservesBreakRanges() throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    let payload = EntryPayload(
        checkIn: "08:00", checkOut: "17:00",
        breaks: [
            .init(mode: "range", durationMinutes: nil, start: "12:00", end: "12:45")
        ], notes: "Offline notes")
    try journal.enqueue(date: "2026-09-29", payload: payload)
    let restored = try OfflineJournal(file: file)
    #expect(restored.snapshot.pending.count == 1)
    #expect(restored.entry("2026-09-29").payload == payload)
    #expect(restored.snapshot.pending[0].id == journal.snapshot.pending[0].id)
    #expect(restored.entry("2026-09-29").exactMinutes == 495)
}

@Test @MainActor func corruptionAndDiskErrorsDoNotDiscardExistingEntries() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "tracy-corrupt-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("broken".utf8).write(to: file)
    #expect(throws: (any Error).self) { try OfflineJournal(file: file) }
    #expect(try String(contentsOf: file, encoding: .utf8) == "broken")
    let unwritable = try OfflineJournal(file: file.appending(path: "nested.json"))
    #expect(throws: (any Error).self) {
        try unwritable.enqueue(date: "2026-09-29", payload: EntryPayload(checkIn: "08:00"))
    }
    #expect(unwritable.snapshot.pending.isEmpty)
}

private actor MockServer: EntrySyncService {
    var entries: [String: WorkEntry] = [:]
    var requests: [UUID] = []
    var failAfterSaving = false
    var failNetwork = false
    var reject = false

    func configure(failAfterSaving: Bool = false, failNetwork: Bool = false, reject: Bool = false) {
        self.failAfterSaving = failAfterSaving
        self.failNetwork = failNetwork
        self.reject = reject
    }
    func change(_ entry: WorkEntry) { entries[entry.date] = entry }
    func entry(_ date: String) async throws -> WorkEntry { entries[date] ?? .empty(date: date) }
    func save(_ date: String, payload: EntryPayload, revision: String, mutationID: UUID) async throws
        -> WorkEntry
    {
        requests.append(mutationID)
        if failNetwork { throw URLError(.notConnectedToInternet) }
        if reject { throw TracyError.rejected("Invalid entry") }
        var current = entries[date] ?? .empty(date: date)
        if current.clientMutationId == mutationID.uuidString { return current }
        guard current.revision == revision else { throw TracyError.conflict }
        current.checkIn = payload.checkIn
        current.checkOut = payload.checkOut
        current.checkOutNextDay = payload.checkOutNextDay
        current.breaks = payload.breaks
        current.notes = payload.notes
        current.revision = UUID().uuidString
        current.clientMutationId = mutationID.uuidString
        current.saved = true
        entries[date] = current
        if failAfterSaving {
            failAfterSaving = false
            throw URLError(.networkConnectionLost)
        }
        return current
    }
}

@Test @MainActor func syncRetriesLostResponseWithoutDuplicatingOrLosingNewerEdits() async throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    let server = MockServer()
    try journal.enqueue(date: "2026-09-29", payload: .init(checkIn: "08:00", notes: "First"))
    let originalID = journal.snapshot.pending[0].id
    await server.configure(failAfterSaving: true)
    await #expect(throws: URLError.self) { try await JournalSynchronizer.synchronize(journal, using: server) }
    #expect(journal.snapshot.pending.count == 1)
    // A later edit is added before retrying an uncertain response.
    try journal.enqueue(
        date: "2026-09-29", payload: .init(checkIn: "08:00", checkOut: "17:00", notes: "Second"))
    let restored = try OfflineJournal(file: file)
    try await JournalSynchronizer.synchronize(restored, using: server)
    #expect(restored.snapshot.pending.isEmpty)
    #expect(try await server.entry("2026-09-29").notes == "Second")
    #expect(await server.requests.filter { $0 == originalID }.count == 2)
}

@Test @MainActor func conflictBlocksOnlyItsDayAndSurvivesRestart() async throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    let server = MockServer()
    var remote = WorkEntry.empty(date: "2026-09-29")
    remote.revision = "web-revision"
    remote.notes = "Web entry"
    await server.change(remote)
    try journal.enqueue(date: remote.date, payload: .init(checkIn: "08:00", notes: "Offline first"))
    try journal.enqueue(date: remote.date, payload: .init(checkIn: "08:00", notes: "Offline latest"))
    try journal.enqueue(date: "2026-09-30", payload: .init(checkIn: "09:00"))
    try await JournalSynchronizer.synchronize(journal, using: server)
    #expect(journal.snapshot.pending.count == 2)
    #expect(journal.snapshot.pending[0].conflict?.notes == "Web entry")
    let restored = try OfflineJournal(file: file)
    try await JournalSynchronizer.synchronize(restored, using: server)
    #expect(await server.requests.count == 2)  // Conflicted day's dependent edit never sends.
    try restored.resolve(date: remote.date, useLocal: true, server: remote)
    try await JournalSynchronizer.synchronize(restored, using: server)
    #expect(restored.snapshot.pending.isEmpty)
    #expect(try await server.entry(remote.date).notes == "Offline latest")
}

@Test @MainActor func offlineAndRejectedRequestsKeepDataAndCanBeCorrected() async throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    let server = MockServer()
    try journal.enqueue(date: "2026-09-29", payload: .init(checkIn: "08:00", notes: "Keep me"))
    await server.configure(failNetwork: true)
    await #expect(throws: URLError.self) { try await JournalSynchronizer.synchronize(journal, using: server) }
    #expect(journal.snapshot.pending.count == 1)
    await server.configure(reject: true)
    try await JournalSynchronizer.synchronize(journal, using: server)
    #expect(journal.snapshot.pending.first?.error == "Invalid entry")
    try journal.enqueue(date: "2026-09-29", payload: .init(checkIn: "09:00", notes: "Corrected"))
    #expect(journal.snapshot.pending.count == 1)
    await server.configure()
    try await JournalSynchronizer.synchronize(journal, using: server)
    #expect(journal.snapshot.pending.isEmpty)
    #expect(journal.entry("2026-09-29").notes == "Corrected")
}

@Test @MainActor func defaultBreakSurvivesSubsequentOfflineEdits() throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    let day = "2026-09-29"
    try journal.enqueue(date: day, payload: .init(checkIn: "08:00"))
    try journal.enqueue(date: day, payload: .init(checkIn: "08:00", checkOut: "17:00"))
    #expect(journal.entry(day).breaks == [.init(automatic: true, durationMinutes: 30)])
    var edited = journal.entry(day).payload
    edited.notes = "A later note"
    try journal.enqueue(date: day, payload: edited)
    #expect(journal.snapshot.pending.last?.payload.breaks == [.init(automatic: true, durationMinutes: 30)])
    edited.breaks = []
    try journal.enqueue(date: day, payload: edited)
    #expect(journal.entry(day).breaks.isEmpty)  // An explicit correction stays intentional.
    #expect(
        EntryPayload(checkIn: "08:00", checkOut: "12:30").applyingDefaultBreak(previous: .init()).breaks
            .isEmpty)
}

@Test @MainActor func useServerResolutionPreservesOtherPendingDays() throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    try journal.enqueue(date: "2026-09-29", payload: .init(checkIn: "08:00"))
    try journal.enqueue(date: "2026-09-30", payload: .init(checkIn: "09:00"))
    var remote = WorkEntry.empty(date: "2026-09-29")
    remote.notes = "Keep server"
    try journal.resolve(date: remote.date, useLocal: false, server: remote)
    #expect(journal.snapshot.pending.map(\.date) == ["2026-09-30"])
    #expect(journal.entry(remote.date).notes == "Keep server")
}

@Test @MainActor func journalsAreIsolatedByAccount() throws {
    let (first, firstFile) = try journal()
    let (second, secondFile) = try journal()
    defer {
        try? FileManager.default.removeItem(at: firstFile)
        try? FileManager.default.removeItem(at: secondFile)
    }
    try first.enqueue(date: "2026-09-29", payload: .init(checkIn: "08:00", notes: "First account"))
    #expect(second.snapshot.pending.isEmpty)
    #expect(second.entry("2026-09-29").notes.isEmpty)
}

@Test @MainActor func editorUsesRevisionItOpenedEvenIfBackgroundRefreshChangesCache() async throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    var original = WorkEntry.empty(date: "2026-09-29")
    original.revision = "opened-revision"
    try journal.cache(entries: [original])
    let server = MockServer()
    var refreshed = original
    refreshed.revision = "new-web-revision"
    refreshed.notes = "New web edit"
    await server.change(refreshed)
    try journal.cache(entries: [refreshed])
    try journal.enqueue(
        date: original.date, payload: .init(checkIn: "08:00", notes: "Edited old screen"),
        baseRevision: original.revision)
    try await JournalSynchronizer.synchronize(journal, using: server)
    #expect(journal.snapshot.pending.first?.conflict?.notes == "New web edit")
    #expect(try await server.entry(original.date).notes == "New web edit")
}

@MainActor @Test func accountCacheErasurePersists() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "erase-\(UUID().uuidString).json")
    let journal = try OfflineJournal(file: file)
    try journal.cache(entries: [.empty(date: "2026-09-30")])
    #expect(FileManager.default.fileExists(atPath: file.path))
    try journal.erase()
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(try OfflineJournal(file: file).snapshot.entries.isEmpty)
}

@Test func liveSignOffEstimate() {
    var entry = WorkEntry.empty(date: "2026-10-12")
    entry.checkIn = "08:00"
    func at(_ clock: String) -> Date {
        ISO8601DateFormatter().date(from: "2026-10-12T\(clock):00Z")!
    }
    func estimate(_ clock: String, rounding: Int = 15) -> SignOffEstimate? {
        SignOffEstimate.project(entry, now: at(clock), timezone: "UTC", rounding: rounding)
    }
    #expect(estimate("08:00")?.exactMinutes == 0)
    #expect(estimate("12:30")?.exactMinutes == 270)
    #expect(estimate("12:59")?.breakMinutes == 0)
    #expect(estimate("14:00")?.exactMinutes == 360)
    #expect(estimate("14:01")?.exactMinutes == 331)
    #expect(estimate("14:01")?.billableMinutes == 345)
    #expect(estimate("14:01")?.breakMinutes == 30)
    #expect(estimate("16:31", rounding: 1)?.billableMinutes == 481)
    #expect(estimate("16:31")?.progress == 1)
    #expect(estimate("07:59") == nil)
    #expect(entry.checkOut == nil && entry.breaks.isEmpty)
    #expect(SignOffEstimate.project(entry, now: at("12:31"), timezone: "Pacific/Auckland") == nil)
    entry.breaks = [.init(durationMinutes: 45)]
    #expect(estimate("16:00")?.exactMinutes == 435)
    entry.checkOut = "17:00"
    #expect(estimate("18:00") == nil)
}

@Test func statisticsIncludeEstimateOnce() throws {
    let fixture = """
    {"start":"2026-10-12","end":"2026-10-18",
     "summary":{"exact_minutes":480,"billable_minutes":480,"target_minutes":2400,"balance_minutes":-1920,"completed_days":1},
     "days":[{"date":"2026-10-12","weekday":"Monday","is_weekend":false,"holiday":null,"is_day_off":false,"is_workday":true,"expected_minutes":480,"exact_minutes":0,"billable_minutes":0,"balance_minutes":-480,"status":"in_progress","notes":""}]}
    """
    let saved = try TracyAPI.decoder.decode(Statistics.self, from: Data(fixture.utf8))
    let estimate = SignOffEstimate(exactMinutes: 241, billableMinutes: 255, breakMinutes: 30)
    let projected = saved.projecting(estimate, date: "2026-10-12")
    #expect(projected.summary.exactMinutes == 721)
    #expect(projected.summary.billableMinutes == 735)
    #expect(projected.summary.balanceMinutes == -1665)
    #expect(projected.summary.completedDays == 1)
    #expect(projected.days[0].status == "in_progress")
    #expect(projected.days[0].balanceMinutes == -225)
    #expect(projected.projecting(estimate, date: "2026-10-12").summary.exactMinutes == 721)
    #expect(saved.summary.exactMinutes == 480)
    #expect(saved.projecting(estimate, date: "2025-01-01").summary.exactMinutes == 480)
}

@Test func pendingCheckoutRemainsInStatistics() throws {
    let fixture = """
    {"start":"2026-10-12","end":"2026-10-18",
     "summary":{"exact_minutes":0,"billable_minutes":0,"target_minutes":480,"balance_minutes":-480,"completed_days":0},
     "days":[{"date":"2026-10-12","weekday":"Monday","is_weekend":false,"holiday":null,"is_day_off":false,"is_workday":true,"expected_minutes":480,"exact_minutes":0,"billable_minutes":0,"balance_minutes":-480,"status":"in_progress","notes":""}]}
    """
    let saved = try TracyAPI.decoder.decode(Statistics.self, from: Data(fixture.utf8))
    var entry = WorkEntry.empty(date: "2026-10-12")
    entry.status = "complete"
    entry.exactMinutes = 332
    entry.billableMinutes = 345
    let pending = saved.includingPending([entry])
    #expect(pending.summary.billableMinutes == 345)
    #expect(pending.summary.exactMinutes == 332)
    #expect(pending.summary.balanceMinutes == -135)
    #expect(pending.summary.completedDays == 1)
    #expect(pending.monthForecast(today: entry.date).billableMinutes == 345)
    #expect(pending.includingPending([entry]).summary.billableMinutes == 345)
    #expect(pending.includingPending([entry]).summary.completedDays == 1)
    entry.status = "in_progress"
    entry.exactMinutes = nil
    entry.billableMinutes = nil
    let reopened = pending.includingPending([entry]).projecting(
        SignOffEstimate(exactMinutes: 361, billableMinutes: 375, breakMinutes: 0), date: entry.date)
    #expect(reopened.summary.billableMinutes == 375)
    #expect(reopened.summary.completedDays == 0)
    #expect(reopened.monthForecast(today: entry.date).billableMinutes == 480)
    #expect(pending.includingPending([.empty(date: entry.date)]).summary.billableMinutes == 0)
    #expect(pending.includingPending([.empty(date: "2026-10-19")]).summary.billableMinutes == 345)
}

@Test @MainActor func reopenAndRepeatedResume() throws {
    let closed = EntryPayload(checkIn: "08:00", checkOut: "13:00",
                              breaks: [.init(durationMinutes: 30)], notes: "Keep")
    let undo = try closed.reopened()
    #expect(undo.checkIn == "08:00")
    #expect(undo.checkOut == nil)
    #expect(undo.breaks == closed.breaks)
    #expect(undo.notes == "Keep")
    var resumed = try closed.reopened(resumeAt: "14:00")
    #expect(resumed.breaks.count == 2)
    #expect(resumed.breaks.last?.start == "13:00")
    #expect(resumed.breaks.last?.end == "14:00")
    resumed.checkOut = "16:00"
    resumed = try resumed.reopened(resumeAt: "16:30")
    #expect(resumed.breaks.count == 3)
    #expect(try closed.reopened(resumeAt: "13:00").breaks.count == 1)
    #expect(throws: TracyError.self) { try closed.reopened(resumeAt: "12:00") }
    #expect(throws: TracyError.self) { try undo.reopened() }
    var overnight = closed
    overnight.checkOutNextDay = true
    #expect(throws: TracyError.self) { try overnight.reopened(resumeAt: "14:00") }
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    try journal.enqueue(date: "2026-10-15", payload: resumed)
    let restored = try OfflineJournal(file: file)
    #expect(restored.entry("2026-10-15").payload == resumed)
    var entry = restored.entry("2026-10-15")
    let now = ISO8601DateFormatter().date(from: "2026-10-15T17:00:00Z")!
    #expect(SignOffEstimate.project(entry, now: now, timezone: "UTC")?.exactMinutes == 420)
    entry.checkOut = "17:00"
    #expect(entry.payload.validationMessage == nil)
}

@Test @MainActor func removedBreakDoesNotLeaveStaleDeductionOffline() throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    let day = "2026-10-15"
    var saved = WorkEntry.empty(date: day)
    saved.checkIn = "08:00"
    saved.checkOut = "17:00"
    saved.breaks = [.init(durationMinutes: 30)]
    saved.breakMinutes = 30
    try journal.cache(entries: [saved])
    var payload = saved.payload
    payload.breaks = []
    try journal.enqueue(date: day, payload: payload)
    #expect(journal.entry(day).breaks.isEmpty)
    #expect(journal.entry(day).breakMinutes == 0)
    let reopened = try OfflineJournal(file: file)
    #expect(reopened.entry(day).breakMinutes == 0)
    payload.breaks = [.init(mode: "range", durationMinutes: nil, start: "23:50", end: "00:10")]
    try reopened.enqueue(date: day, payload: payload)
    #expect(reopened.entry(day).breakMinutes == 20)
}

@Test @MainActor func projectBookingsSurviveOfflineAndValidateBillableLimit() throws {
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    try journal.cacheProjects(ProjectCatalog(projects: [Project(id: 1, name: "X"), Project(id: 2, name: "Y")], defaultProjectId: 1))
    let payload = EntryPayload(checkIn: "08:00", checkOut: "12:00", projectAllocations: [.init(projectId: 2, minutes: 120)], defaultProjectId: 1)
    try journal.enqueue(date: "2026-10-22", payload: payload)
    let reopened = try OfflineJournal(file: file)
    #expect(reopened.entry("2026-10-22").projectAllocations == payload.projectAllocations)
    #expect(reopened.entry("2026-10-22").defaultProjectId == 1)
    #expect(reopened.snapshot.projectCatalog?.projects.count == 2)
    var invalid = payload
    invalid.projectAllocations = [.init(projectId: 2, minutes: 241)]
    #expect(invalid.bookingValidation(rounding: 15) != nil)
    invalid.checkOut = "12:01"
    #expect(invalid.bookingValidation(rounding: 15) == nil)
    invalid.projectAllocations = [.init(projectId: 0, minutes: 120)]
    #expect(invalid.validationMessage != nil)
    let data = try TracyAPI.encode(EntryPayload(projectAllocations: []))
    let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    #expect(json["default_project_id"] is NSNull)
}

@Test func projectTimeBreakdownIncludesTimedAndManualBookings() {
    let sessions = EntryPayload(sessions: [
        .init(projectId: 3, start: 480, end: 630),
        .init(projectId: 7, start: 645, end: 700),
    ])
    #expect(sessions.projectTimeBreakdown(billableMinutes: 210, rounding: 15) == [
        .init(projectId: 3, minutes: 150),
        .init(projectId: 7, minutes: 60),
    ])

    let bookings = EntryPayload(
        projectAllocations: [.init(projectId: 7, minutes: 120)], defaultProjectId: 3)
    #expect(bookings.projectTimeBreakdown(billableMinutes: 255, rounding: 15) == [
        .init(projectId: 3, minutes: 135),
        .init(projectId: 7, minutes: 120),
    ])
}

@Test func automaticBreakDisappearsWhenCheckoutShortened() {
    var payload = EntryPayload(checkIn: "08:44", checkOut: "17:00").applyingDefaultBreak(previous: .init())
    #expect(payload.breaks.first?.automatic == true)
    payload.checkOut = "14:16"
    #expect(payload.removingPrematureAutomaticBreaks.breaks.isEmpty)
    #expect(payload.removingPrematureAutomaticBreaks.exactMinutes == 332)
    payload.checkOut = "14:44"
    #expect(payload.removingPrematureAutomaticBreaks.breaks.isEmpty)
    payload.breaks[0].automatic = false
    #expect(payload.removingPrematureAutomaticBreaks.breaks.count == 1)
}

@Test func roundedBillableDayMeetsReviewTarget() throws {
    let data = try JSONSerialization.data(withJSONObject: [
        "date": "2026-10-22", "weekday": "Thursday", "is_weekend": false,
        "is_day_off": false, "is_workday": true, "expected_minutes": 480,
        "exact_minutes": 474, "billable_minutes": 480, "balance_minutes": 0,
        "status": "complete", "notes": "",
    ])
    let day = try TracyAPI.decoder.decode(DaySummary.self, from: data)
    #expect(!day.needsAttention(today: "2026-10-23"))
    #expect(day.label(today: "2026-10-23") == "Entered")
}

@Test @MainActor func timedSessionsSurviveOfflineAndExcludeGaps() throws {
    var payload = EntryPayload()
    for (checkout, minute, project) in [(false,480,1),(true,630,1),(false,645,2),(true,1140,2),(false,1170,1),(true,1200,1)] {
        payload = try payload.sessionAction(checkOut: checkout, minute: minute, projectId: project)
    }
    #expect(payload.exactMinutes == 645)
    #expect(payload.sessions?.map(\.deduction) == [0,30,0])
    #expect(payload.checkIn == "08:00" && payload.checkOut == "20:00")
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    try journal.enqueue(date: "2026-10-28", payload: payload)
    let restored = try OfflineJournal(file: file).entry("2026-10-28")
    #expect(restored.sessions == payload.sessions)
    #expect(restored.billableMinutes == 645)
    #expect(restored.breakMinutes == 30)
    let encoded = try TracyAPI.encode(payload)
    let json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    #expect((json["sessions"] as? [[String: Any]])?.count == 3)
    payload.sessions?[1].end = 977
    #expect(payload.sessions?[1].deduction == 0)
    payload.sessions?[1].end = 1140
    payload.sessions?[1].breakMinutes = 0
    #expect(payload.exactMinutes == 675)
    let undo = try payload.reopened()
    #expect(undo.sessions?.last?.end == nil)
    #expect(undo.sessions?.count == 3)
    #expect(throws: TracyError.self) { try payload.sessionAction(checkOut: false, minute: 1199, projectId: 1) }
    let resumed = try payload.sessionAction(checkOut: false, minute: 1230, projectId: 2)
    #expect(resumed.sessions?.count == 4)
    #expect(throws: TracyError.self) { try resumed.sessionAction(checkOut: false, minute: 1240, projectId: 2) }
    let switched = try resumed.sessionAction(checkOut: false, minute: 1240, projectId: 1)
    #expect(switched.sessions?.suffix(2) == [
        WorkSession(projectId: 2, start: 1230, end: 1240), WorkSession(projectId: 1, start: 1240)
    ])
    #expect(switched.checkOut == nil)
    #expect(switched.exactMinutes == 685)
}

@Test func overnightSwitchRoundsOnceAndCreditsRepeatedProject() throws {
    let active = EntryPayload(checkIn: "23:30", defaultProjectId: 1)
    let earlier = try active.prependingSession(minutes: 30, projectId: 2)
    let switched = try earlier.sessionAction(checkOut: false, minute: 1453, projectId: 2)
    let finished = try switched.sessionAction(checkOut: true, minute: 1471, projectId: 2)
    #expect(finished.checkIn == "23:00" && finished.checkOut == "00:31")
    #expect(finished.checkOutNextDay && finished.exactMinutes == 91)
    #expect(finished.projectTimeBreakdown(billableMinutes: nil, rounding: 15) == [
        .init(projectId: 1, minutes: 43), .init(projectId: 2, minutes: 62),
    ])
    let resumed = try finished.reopened()
    #expect(resumed.sessions == switched.sessions && resumed.exactMinutes == 73)
}

@Test func switchingPreservesProjectBreaksAndNotes() throws {
    let day = EntryPayload(checkIn: "08:21", breaks: [WorkBreak(durationMinutes: 10)], notes: "Keep", defaultProjectId: 1)
    let switched = try day.sessionAction(checkOut: false, minute: 600, projectId: 2)
    #expect(switched.sessions == [
        WorkSession(projectId: 1, start: 501, end: 600, breakMinutes: 10), WorkSession(projectId: 2, start: 600)
    ])
    #expect(switched.notes == "Keep" && switched.exactMinutes == 89)
    #expect(throws: TracyError.self) { try day.sessionAction(checkOut: false, minute: 501, projectId: 2) }
    #expect(throws: TracyError.self) { try day.sessionAction(checkOut: false, minute: 490, projectId: 2) }
}

@Test @MainActor func prependKeepsRunningProjectAndPersistsOffline() throws {
    let original = EntryPayload(checkIn: "08:21", notes: "Keep", defaultProjectId: 1)
    let day = try original.prependingSession(minutes: 30, projectId: 2)
    #expect(day.sessions == [
        WorkSession(projectId: 2, start: 471, end: 501), WorkSession(projectId: 1, start: 501)
    ])
    #expect(day.checkIn == "07:51" && day.checkOut == nil)
    #expect(day.exactMinutes == 30 && day.notes == "Keep")
    let switched = try day.sessionAction(checkOut: false, minute: 601, projectId: 3)
    let earlier = try switched.prependingSession(minutes: 15, projectId: 1)
    #expect(Array(earlier.sessions!.dropFirst()) == switched.sessions)
    #expect(earlier.sessions?.first == WorkSession(projectId: 1, start: 456, end: 471))
    let (journal, file) = try journal()
    defer { try? FileManager.default.removeItem(at: file) }
    try journal.enqueue(date: "2026-10-28", payload: earlier)
    let restored = try OfflineJournal(file: file).entry("2026-10-28")
    #expect(restored.sessions == earlier.sessions && restored.status == "in_progress")
    #expect(throws: TracyError.self) { try original.prependingSession(minutes: 502, projectId: 2) }
    #expect(throws: TracyError.self) { try original.prependingSession(minutes: 0, projectId: 2) }
    #expect(throws: TracyError.self) { try EntryPayload().prependingSession(minutes: 5, projectId: 2) }
    let full = EntryPayload(sessions: (10..<60).map { WorkSession(projectId: 1, start: $0, end: $0 + 1) })
    #expect(throws: TracyError.self) { try full.prependingSession(minutes: 5, projectId: 2) }
}

@Test func sessionEstimateRemindersAndManualBreakRemoval() throws {
    var entry = WorkEntry.empty(date: "2026-10-28")
    entry.sessions = [.init(projectId: 1, start: 480, end: 630), .init(projectId: 2, start: 645)]
    entry.checkIn = "08:00"
    let now = WorkdayDates.date(entry.date, minutes: 1140, timezone: "UTC")!
    let estimate = SignOffEstimate.project(entry, now: now, timezone: "UTC")
    #expect(estimate?.exactMinutes == 615)
    #expect(estimate?.breakMinutes == 30)
    let corrected = try WorkdayDates.checkout(now, day: entry.date, timezone: "UTC", payload: entry.payload)
    #expect(corrected.sessions?.last?.end == 1140)
    #expect(corrected.exactMinutes == 615)
    let reminders = WorkdayReminder.plan(entry: entry, timezone: "UTC", now: WorkdayDates.date(entry.date, minutes: 645, timezone: "UTC")!)
    #expect(reminders.first { $0.kind == .eightHours }?.fireDate == WorkdayDates.date(entry.date, minutes: 975, timezone: "UTC"))
    #expect(reminders.first { $0.kind == .automaticBreak }?.fireDate == WorkdayDates.date(entry.date, minutes: 1006, timezone: "UTC"))
    let legacy = EntryPayload(checkIn: "08:00", checkOut: "17:00", breaks: [])
    let resumed = try legacy.sessionAction(checkOut: false, minute: 1050, projectId: 1)
    #expect(resumed.sessions?.first?.breakMinutes == 0)
    #expect(resumed.exactMinutes == 540)
}


@Test func monthForecastRespectsCalendarAndCompletedDays() {
    func day(_ date: String, _ minutes: Int = 0, _ status: String = "empty", _ workday: Bool = true) -> DaySummary {
        DaySummary(date: date, weekday: "Monday", isWeekend: false, holiday: nil,
                   isDayOff: !workday, isWorkday: workday, expectedMinutes: workday ? 480 : 0,
                   exactMinutes: minutes, billableMinutes: minutes, balanceMinutes: minutes - 480,
                   status: status, notes: "")
    }
    var statistics = Statistics(start: "2026-10-01", end: "2026-10-31",
        summary: .init(exactMinutes: 900, billableMinutes: 900, targetMinutes: 2400, balanceMinutes: -1500, completedDays: 1),
        days: [day("2026-10-01"), day("2026-10-26", 300, "in_progress"),
               day("2026-10-27", 600, "complete"), day("2026-10-28"),
               day("2026-10-29", 0, "empty", false), day("2026-10-31", 0, "empty", false)])
    #expect(statistics.monthForecast(today: "2026-10-26") == MonthForecast(billableMinutes: 1560, balanceMinutes: -840, remainingDays: 2))
    #expect(statistics.monthForecast(today: "2026-11-01") == MonthForecast(billableMinutes: 900, balanceMinutes: -1500, remainingDays: 0))
    statistics.days[1] = day("2026-10-26", 540, "in_progress")
    statistics.summary.billableMinutes = 1140
    #expect(statistics.monthForecast(today: "2026-10-26").billableMinutes == 1620)
    statistics.days[1] = day("2026-10-26", 240, "complete")
    statistics.summary.billableMinutes = 840
    #expect(statistics.monthForecast(today: "2026-10-26").billableMinutes == 1320)
    let reopened = statistics.projecting(SignOffEstimate(exactMinutes: 300, billableMinutes: 300, breakMinutes: 0), date: "2026-10-26")
    #expect(reopened.monthForecast(today: "2026-10-26").billableMinutes == 1560)
}

@Test func dateOnlyFormattingPreservesCalendarDay() {
    for key in ["2026-11-02", "2024-02-29", "2026-12-31"] {
        #expect(Clock.day(Clock.date(key), timezone: "UTC") == key)
        #expect(!Clock.title(key).isEmpty)
    }
    #expect(Clock.date("2026-02-30") == .distantPast)
    #expect(Clock.date("not-a-date") == .distantPast)
}
