import Foundation

/// Start/end of an event in the form EventKit is given them.
///
/// All-day convention used throughout: `start` is local midnight of the first day and `end` is
/// 23:59:59 on the *last* day (inclusive), which is also what EventKit reports for all-day events.
/// A one-day all-day event therefore has start and end on the same calendar day. That end value
/// lies inside the last day whether EventKit treats an all-day end as "the day containing end"
/// or as an exclusive instant, so it cannot add or drop a day.
struct EventTiming: Sendable, Equatable {
    let start: Date
    let end: Date
    let isAllDay: Bool
}

enum EventTimingLogic {
    static let defaultTimedDuration: TimeInterval = 3600

    static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    // MARK: All-day maths

    /// EventKit start/end for an all-day event covering `firstDay` … `lastDay` (inclusive).
    /// Both inputs may be any instant within the day.
    static func allDayTiming(firstDay: Date, lastDay: Date, calendar: Calendar) -> EventTiming {
        let start = calendar.startOfDay(for: firstDay)
        let lastStart = max(calendar.startOfDay(for: lastDay), start)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: lastStart) ?? lastStart.addingTimeInterval(86_400)
        return EventTiming(start: start, end: nextMidnight.addingTimeInterval(-1), isAllDay: true)
    }

    /// Start of the last day of an all-day event, accepting either end convention EventKit may
    /// use (23:59:59 on the last day, or midnight after it), or end == start.
    static func allDayLastDay(start: Date, end: Date, calendar: Calendar) -> Date {
        let firstDay = calendar.startOfDay(for: start)
        guard end > start else { return firstDay }
        return max(calendar.startOfDay(for: end.addingTimeInterval(-1)), firstDay)
    }

    /// Number of calendar days an all-day event covers (≥ 1).
    static func allDayDayCount(start: Date, end: Date, calendar: Calendar) -> Int {
        let firstDay = calendar.startOfDay(for: start)
        let lastDay = allDayLastDay(start: start, end: end, calendar: calendar)
        let days = calendar.dateComponents([.day], from: firstDay, to: lastDay).day ?? 0
        return max(days, 0) + 1
    }

    // MARK: Create

    /// Resolve the timing of a new event.
    ///
    /// - A date-only `start` means all-day unless `isAllDay` is explicitly false, which is rejected.
    /// - All-day: `end` (optional) is the last day, inclusive; omitted = same day.
    /// - Timed: omitted `end` = start + 1 hour; `end` must be after `start`.
    static func forCreate(start: ParsedDate, end: ParsedDate?, isAllDay: Bool?, calendar: Calendar) throws -> EventTiming {
        if isAllDay == false, start.isDateOnly {
            throw CalendarError.invalidArgument(parameter: "start_date", reason: "is a date without a time, but is_all_day is false. Give a time (e.g. 2026-03-15T14:00) for a timed event, or omit is_all_day.")
        }
        let allDay = isAllDay ?? start.isDateOnly
        if allDay {
            let lastDay = end?.date ?? start.date
            guard calendar.startOfDay(for: lastDay) >= calendar.startOfDay(for: start.date) else {
                throw CalendarError.invalidArgument(parameter: "end_date", reason: "is before start_date. For all-day events end_date is the last day of the event (inclusive).")
            }
            return allDayTiming(firstDay: start.date, lastDay: lastDay, calendar: calendar)
        }
        let endDate = end?.date ?? start.date.addingTimeInterval(defaultTimedDuration)
        guard endDate > start.date else {
            throw CalendarError.invalidArgument(parameter: "end_date", reason: "must be after start_date for a timed event.")
        }
        return EventTiming(start: start.date, end: endDate, isAllDay: false)
    }

    // MARK: Update

    /// Resolve the new timing of an existing occurrence.
    ///
    /// - Whether the result is all-day: `isAllDay` if given, else a date-only `start` makes it
    ///   all-day and a timed `start` makes it timed, else unchanged.
    /// - Only `start` given: the original duration is kept (whole days for all-day events,
    ///   exact seconds for timed events).
    /// - Only `end` given: it must still be after the (unchanged) start.
    /// - Timed → all-day without dates: covers the days the timed event touched.
    /// - All-day → timed requires a `start` with a time; `end` defaults to start + 1 hour.
    static func forUpdate(
        existing: EventTiming, start: ParsedDate?, end: ParsedDate?, isAllDay: Bool?, calendar: Calendar
    ) throws -> EventTiming {
        if isAllDay == false, let start, start.isDateOnly {
            throw CalendarError.invalidArgument(parameter: "start_date", reason: "is a date without a time, but is_all_day is false. Give a time for a timed event.")
        }
        let allDay = isAllDay ?? start.map(\.isDateOnly) ?? existing.isAllDay

        if allDay {
            let firstDay = calendar.startOfDay(for: start?.date ?? existing.start)
            let lastDay: Date
            if let end {
                lastDay = calendar.startOfDay(for: end.date)
                guard lastDay >= firstDay else {
                    throw CalendarError.invalidArgument(parameter: "end_date", reason: "is before the start day. For all-day events end_date is the last day of the event (inclusive).")
                }
            } else if existing.isAllDay {
                let span = allDayDayCount(start: existing.start, end: existing.end, calendar: calendar) - 1
                lastDay = calendar.date(byAdding: .day, value: span, to: firstDay) ?? firstDay
            } else if start != nil {
                lastDay = firstDay
            } else {
                lastDay = max(calendar.startOfDay(for: max(existing.end.addingTimeInterval(-1), existing.start)), firstDay)
            }
            return allDayTiming(firstDay: firstDay, lastDay: lastDay, calendar: calendar)
        }

        let newStart: Date
        let newEnd: Date
        if existing.isAllDay {
            guard let start, !start.isDateOnly else {
                throw CalendarError.invalidArgument(parameter: "start_date", reason: "with a time is required to change an all-day event into a timed event.")
            }
            newStart = start.date
            newEnd = end?.date ?? newStart.addingTimeInterval(defaultTimedDuration)
        } else {
            newStart = start?.date ?? existing.start
            if let end {
                newEnd = end.date
            } else if start != nil {
                newEnd = newStart.addingTimeInterval(existing.end.timeIntervalSince(existing.start))
            } else {
                newEnd = existing.end
            }
        }
        guard newEnd > newStart else {
            let reason = start == nil
                ? "must be after the event's current start (\(DateFormatting.dateTime(newStart, timeZone: calendar.timeZone)))."
                : "must be after start_date for a timed event."
            throw CalendarError.invalidArgument(parameter: "end_date", reason: reason)
        }
        return EventTiming(start: newStart, end: newEnd, isAllDay: false)
    }

    // MARK: Query ranges

    static let maxQueryDays = 90

    /// Range for get/search. A date-only `end` includes that whole day (so start = end = a date
    /// means "that day"). The range must be non-empty and at most 90 days.
    static func queryRange(start: ParsedDate, end: ParsedDate, calendar: Calendar) throws -> (start: Date, end: Date) {
        let rangeStart = start.date
        var rangeEnd = end.date
        if end.isDateOnly {
            rangeEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end.date)) ?? rangeEnd
        }
        guard rangeEnd > rangeStart else {
            throw CalendarError.invalidArgument(parameter: "end_date", reason: "must be after start_date (a date-only end_date includes that whole day).")
        }
        let limit = calendar.date(byAdding: .day, value: maxQueryDays, to: rangeStart) ?? rangeStart.addingTimeInterval(Double(maxQueryDays) * 86_400)
        guard rangeEnd <= limit else {
            throw CalendarError.invalidArgument(parameter: "end_date", reason: "is too far after start_date: the range may cover at most \(maxQueryDays) days.")
        }
        return (rangeStart, rangeEnd)
    }
}
