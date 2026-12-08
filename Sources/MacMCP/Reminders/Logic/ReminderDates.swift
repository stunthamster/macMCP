import Foundation

/// Pure helpers for reminder due dates: building `dueDateComponents`, reading them back,
/// formatting and range filtering. No EventKit dependency.
enum ReminderDates {
    static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    // MARK: Building

    /// Build the components to store for a parsed `due_date`.
    ///
    /// - Date-only input (`2026-03-15`) becomes an all-day due date: year/month/day only, with a
    ///   Gregorian calendar and **no** time zone (a floating date, which is how EventKit represents
    ///   all-day reminders).
    /// - Timed input keeps year/month/day/hour/minute in `timeZone` (the user's zone; inputs with
    ///   an explicit offset are converted into it) and sets `components.timeZone = timeZone`, so
    ///   the due time is a fixed instant. Seconds are dropped, as in the Reminders app.
    static func dueSpec(from parsed: ParsedDate, timeZone: TimeZone = .current) -> ReminderDueSpec {
        if parsed.isDateOnly {
            // Components in the zone the value was parsed in, so the calendar day never shifts.
            let ymd = parsed.dateComponents()
            var components = DateComponents()
            components.calendar = gregorian(parsed.timeZone)
            components.year = ymd.year
            components.month = ymd.month
            components.day = ymd.day
            return ReminderDueSpec(components: components, instant: parsed.date, isAllDay: true)
        }
        let calendar = gregorian(timeZone)
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: parsed.date)
        components.calendar = calendar
        components.timeZone = timeZone
        let instant = calendar.date(from: components) ?? parsed.date
        return ReminderDueSpec(components: components, instant: instant, isAllDay: false)
    }

    // MARK: Reading

    /// Interpret stored `dueDateComponents`. Components without an hour are all-day; timed
    /// components are resolved in their own time zone, or `defaultTimeZone` when floating.
    static func due(from components: DateComponents?, defaultTimeZone: TimeZone = .current) -> ReminderDue? {
        guard let components, let year = components.year, let month = components.month, let day = components.day else {
            return nil
        }
        guard let hour = components.hour else {
            return .allDay(year: year, month: month, day: day)
        }
        let calendar = gregorian(components.timeZone ?? defaultTimeZone)
        let clean = DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: components.minute ?? 0, second: components.second ?? 0
        )
        guard let date = calendar.date(from: clean) else { return nil }
        return .timed(date)
    }

    /// The instant used for sorting and range filters: all-day values are the local start of day.
    static func instant(of due: ReminderDue, timeZone: TimeZone = .current) -> Date? {
        switch due {
        case .timed(let date):
            return date
        case .allDay(let year, let month, let day):
            return gregorian(timeZone).date(from: DateComponents(year: year, month: month, day: day))
        }
    }

    // MARK: Formatting

    /// All-day: `2026-03-15 (all-day)`. Timed: local time with offset, `2026-03-15T14:00:00+01:00`.
    static func format(_ due: ReminderDue, timeZone: TimeZone = .current) -> String {
        switch due {
        case .allDay(let year, let month, let day):
            return String(format: "%04d-%02d-%02d", year, month, day) + " (all-day)"
        case .timed(let date):
            return DateFormatting.dateTime(date, timeZone: timeZone)
        }
    }
}

/// A due-date window for `reminders_get_reminders`.
///
/// `due_after` is inclusive (a date-only value means from the start of that local day).
/// `due_before` is inclusive of the given time; a date-only value includes that whole local day.
/// Reminders without a due date never match a non-empty range.
struct ReminderDueRange: Sendable, Equatable {
    var lowerInclusive: Date?
    var upper: Date?
    var upperInclusive: Bool = true

    static let unbounded = ReminderDueRange(lowerInclusive: nil, upper: nil)

    var isUnbounded: Bool { lowerInclusive == nil && upper == nil }

    /// Build from parsed parameters. Returns nil when the window is empty (after > before).
    static func make(after: ParsedDate?, before: ParsedDate?) -> ReminderDueRange? {
        var range = ReminderDueRange(lowerInclusive: after?.date, upper: nil)
        if let before {
            if before.isDateOnly {
                let calendar = ReminderDates.gregorian(before.timeZone)
                range.upper = calendar.date(byAdding: .day, value: 1, to: before.date) ?? before.date
                range.upperInclusive = false
            } else {
                range.upper = before.date
                range.upperInclusive = true
            }
        }
        if let lower = range.lowerInclusive, let upper = range.upper {
            if range.upperInclusive ? lower > upper : lower >= upper { return nil }
        }
        return range
    }

    func contains(_ due: ReminderDue?, timeZone: TimeZone = .current) -> Bool {
        if isUnbounded { return true }
        guard let due, let instant = ReminderDates.instant(of: due, timeZone: timeZone) else { return false }
        if let lowerInclusive, instant < lowerInclusive { return false }
        if let upper {
            if upperInclusive ? instant > upper : instant >= upper { return false }
        }
        return true
    }
}
