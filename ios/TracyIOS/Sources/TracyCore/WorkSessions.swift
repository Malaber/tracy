import Foundation

public struct WorkSession: Codable, Equatable, Sendable {
    public var projectId: Int?
    public var start: Int
    public var end: Int?
    public var breakMinutes: Int?

    public init(projectId: Int?, start: Int, end: Int? = nil, breakMinutes: Int? = nil) {
        self.projectId = projectId; self.start = start; self.end = end; self.breakMinutes = breakMinutes
    }
    public var deduction: Int { breakMinutes ?? ((end ?? start) - start > 360 ? 30 : 0) }
    public var exact: Int { max(0, (end ?? start) - start - deduction) }
    public static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute % 1440 / 60, minute % 60)
    }
}

extension EntryPayload {
    public func projectTimeBreakdown(billableMinutes: Int?, rounding: Int, currentMinute: Int? = nil) -> [ProjectTime] {
        var totals: [Int?: Int] = [:]
        var exact = 0
        var lastProjectId: Int?

        if let sessions {
            for (index, session) in sessions.enumerated() {
                let end = session.end ?? (index == sessions.count - 1 ? currentMinute : nil)
                guard let end, end > session.start else { continue }
                let span = end - session.start
                let deduction = session.breakMinutes ?? (span > 360 ? 30 : 0)
                guard deduction < span else { continue }
                let minutes = span - deduction
                totals[session.projectId, default: 0] += minutes
                exact += minutes
                lastProjectId = session.projectId
            }
            let billable = billableMinutes ?? ((exact + max(1, rounding) - 1) / max(1, rounding) * max(1, rounding))
            if exact > 0 { totals[lastProjectId, default: 0] += max(0, billable - exact) }
        } else {
            for booking in projectAllocations ?? [] {
                totals[booking.projectId, default: 0] += booking.minutes
                exact += booking.minutes
            }
            let total = billableMinutes ?? exact
            totals[defaultProjectId, default: 0] += max(0, total - exact)
        }

        return totals.map { ProjectTime(projectId: $0.key, minutes: $0.value) }
            .filter { $0.minutes > 0 }
            .sorted { left, right in
                switch (left.projectId, right.projectId) {
                case let (left?, right?): left < right
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): false
                }
            }
    }

    public var sessionValidation: String? {
        guard let sessions else { return nil }
        if sessions.count > 50 { return "Use at most 50 sessions." }
        var previousEnd = 0
        for (index, session) in sessions.enumerated() {
            if session.start < previousEnd || !(0..<2880).contains(session.start)
                || (session.end == nil && index != sessions.count - 1) {
                return "Sessions must be ordered without overlaps; only the last may be open."
            }
            if let id = session.projectId, id <= 0 { return "Choose a valid project." }
            if let deduction = session.breakMinutes, !(0...1440).contains(deduction) { return "Choose valid break minutes." }
            if let end = session.end {
                if end > 2880 || end <= session.start || session.deduction >= end - session.start {
                    return "Checkout must follow check-in and breaks must be shorter than the session."
                }
                previousEnd = end
            }
        }
        return nil
    }

    public var normalizedSessions: Self {
        guard let sessions else { return self }
        var result = self
        result.checkIn = sessions.first.map { WorkSession.clock($0.start) }
        result.checkOut = sessions.last?.end.map(WorkSession.clock)
        result.checkOutNextDay = (sessions.last?.end ?? 0) >= 1440
        result.breaks = []
        result.projectAllocations = []
        return result
    }

    private func editableSessions() throws -> [WorkSession] {
        if let sessions { return sessions }
        guard (projectAllocations ?? []).isEmpty else {
            throw TracyError.server("This day has manual project bookings. Keep editing it in the day form; start timed sessions on a new day.")
        }
        if let start = checkIn.flatMap(Clock.minutes) {
            let deduction = breaks.reduce(0) { total, item in
                if item.mode == "duration" { return total + (item.durationMinutes ?? 0) }
                let start = Clock.minutes(item.start ?? "") ?? 0
                let end = Clock.minutes(item.end ?? "") ?? 0
                return total + end - start + (end < start ? 1440 : 0)
            }
            let automatic = !breaks.isEmpty && breaks.allSatisfy { $0.automatic == true }
            return [WorkSession(projectId: defaultProjectId, start: start, end: checkOutTime,
                                breakMinutes: automatic ? nil : (deduction > 0 || checkOut != nil ? deduction : nil))]
        }
        return []
    }

    public func sessionAction(checkOut: Bool, minute: Int, projectId: Int?) throws -> Self {
        var items = try editableSessions()
        if checkOut {
            guard let last = items.last, last.end == nil else { throw TracyError.server("Check in before checking out.") }
            items[items.count - 1].end = minute
            items[items.count - 1].projectId = projectId
        } else {
            if let last = items.last, last.end == nil {
                guard last.projectId != projectId else {
                    throw TracyError.server("Already working on this project. Check out or choose a different project.")
                }
                items[items.count - 1].end = minute
            }
            items.append(WorkSession(projectId: projectId, start: minute))
        }
        return try replacingSessions(items)
    }

    public func prependingSession(minutes: Int, projectId: Int?) throws -> Self {
        var items = try editableSessions()
        guard let first = items.first else { throw TracyError.server("Check in before prepending time.") }
        guard minutes > 0 else { throw TracyError.server("Enter a positive number of whole minutes.") }
        guard minutes <= first.start else {
            throw TracyError.server("The new session cannot start before midnight on this workday.")
        }
        items.insert(WorkSession(projectId: projectId, start: first.start - minutes, end: first.start), at: 0)
        return try replacingSessions(items)
    }

    private func replacingSessions(_ items: [WorkSession]) throws -> Self {
        var result = self
        result.sessions = items
        if let error = result.sessionValidation { throw TracyError.server(error) }
        return result.normalizedSessions
    }

    private var checkOutTime: Int? { checkOut.flatMap(Clock.minutes).map { $0 + (checkOutNextDay ? 1440 : 0) } }
}
