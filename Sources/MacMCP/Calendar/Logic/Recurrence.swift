import Foundation
import MCP

enum RecurrenceFrequency: String, CaseIterable, Sendable {
    case daily, weekly, monthly, yearly
}

enum RecurrenceWeekday: String, CaseIterable, Sendable, Comparable {
    case monday, tuesday, wednesday, thursday, friday, saturday, sunday

    /// Gregorian weekday number (1 = Sunday … 7 = Saturday), same as `EKWeekday.rawValue`.
    var gregorianNumber: Int {
        switch self {
        case .sunday: return 1
        case .monday: return 2
        case .tuesday: return 3
        case .wednesday: return 4
        case .thursday: return 5
        case .friday: return 6
        case .saturday: return 7
        }
    }

    init?(gregorianNumber: Int) {
        guard let day = Self.allCases.first(where: { $0.gregorianNumber == gregorianNumber }) else { return nil }
        self = day
    }

    var shortName: String { String(rawValue.prefix(3)).capitalized }

    /// Monday-first ordering for display.
    static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

enum RecurrenceEnd: Sendable, Equatable {
    case never
    /// Recurrence stops after this instant (23:59:59 on the chosen last day, so an occurrence that
    /// day is included).
    case until(Date)
    case count(Int)
}

/// A simple recurrence rule requested on create.
struct RecurrenceSpec: Sendable, Equatable {
    static let intervalRange = 1...99
    static let countRange = 1...999
    static let parameterNames: Set<String> = ["frequency", "interval", "days_of_week", "until", "count"]

    let frequency: RecurrenceFrequency
    let interval: Int
    /// Only for weekly rules; empty = the start date's weekday.
    let daysOfWeek: [RecurrenceWeekday]
    let end: RecurrenceEnd

    /// Validate the `recurrence` argument of `calendar_create_event`.
    ///
    /// Rules: `frequency` required; `interval` 1…99 (default 1); `days_of_week` only for weekly,
    /// non-empty, no duplicates, and must include the start date's weekday (so the first
    /// occurrence is the event itself); at most one of `until` (a date, the last day on which an
    /// occurrence may fall, not before the start) and `count` (1…999 occurrences, including the
    /// first).
    static func parse(_ object: [String: Value], timing: EventTiming, calendar: Calendar, timeZone: TimeZone) throws -> RecurrenceSpec {
        for key in object.keys where !parameterNames.contains(key) {
            throw CalendarError.unknownParameter(name: "recurrence.\(key)", allowed: parameterNames.map { "recurrence.\($0)" })
        }
        func present(_ key: String) -> Value? {
            guard let v = object[key], v != .null else { return nil }
            return v
        }

        guard let freqValue = present("frequency") else {
            throw CalendarError.invalidArgument(parameter: "recurrence.frequency", reason: "is required when recurrence is given.")
        }
        guard let freqString = freqValue.stringValue, let frequency = RecurrenceFrequency(rawValue: freqString) else {
            throw CalendarError.invalidArgument(parameter: "recurrence.frequency", reason: "must be one of: \(RecurrenceFrequency.allCases.map(\.rawValue).joined(separator: ", ")).")
        }

        var interval = 1
        if let v = present("interval") {
            guard let i = v.intValue, intervalRange.contains(i) else {
                throw CalendarError.invalidArgument(parameter: "recurrence.interval", reason: "must be an integer from \(intervalRange.lowerBound) to \(intervalRange.upperBound).")
            }
            interval = i
        }

        var days: [RecurrenceWeekday] = []
        if let v = present("days_of_week") {
            guard frequency == .weekly else {
                throw CalendarError.invalidArgument(parameter: "recurrence.days_of_week", reason: "is only allowed when frequency is 'weekly'.")
            }
            guard case .array(let items) = v, !items.isEmpty, items.count <= 7 else {
                throw CalendarError.invalidArgument(parameter: "recurrence.days_of_week", reason: "must be a non-empty array of weekday names (monday … sunday).")
            }
            for item in items {
                guard let s = item.stringValue, let day = RecurrenceWeekday(rawValue: s) else {
                    throw CalendarError.invalidArgument(parameter: "recurrence.days_of_week", reason: "must only contain: \(RecurrenceWeekday.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                guard !days.contains(day) else {
                    throw CalendarError.invalidArgument(parameter: "recurrence.days_of_week", reason: "contains '\(day.rawValue)' more than once.")
                }
                days.append(day)
            }
            days.sort()
            let startWeekday = calendar.component(.weekday, from: timing.start)
            guard days.contains(where: { $0.gregorianNumber == startWeekday }) else {
                let name = RecurrenceWeekday(gregorianNumber: startWeekday)?.rawValue ?? "?"
                throw CalendarError.invalidArgument(parameter: "recurrence.days_of_week", reason: "must include the weekday of start_date (\(name)); start the event on the first day it should occur.")
            }
        }

        let untilValue = present("until")
        let countValue = present("count")
        if untilValue != nil, countValue != nil {
            throw CalendarError.invalidArgument(parameter: "recurrence", reason: "may have 'until' or 'count', not both.")
        }
        var end = RecurrenceEnd.never
        if let v = untilValue {
            guard let s = v.stringValue else {
                throw CalendarError.invalidArgument(parameter: "recurrence.until", reason: "must be a date string such as 2026-06-30.")
            }
            let parsed: ParsedDate
            do {
                parsed = try InputValidation.parseDate(s, parameter: "recurrence.until", timeZone: timeZone)
            } catch {
                throw CalendarError.invalidArgument(parameter: "recurrence.until", reason: "is not a valid date. Use a date such as 2026-06-30 (the last day an occurrence may fall on).")
            }
            let lastDay = calendar.startOfDay(for: parsed.date)
            guard lastDay >= calendar.startOfDay(for: timing.start) else {
                throw CalendarError.invalidArgument(parameter: "recurrence.until", reason: "is before start_date.")
            }
            let next = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay.addingTimeInterval(86_400)
            end = .until(next.addingTimeInterval(-1))
        } else if let v = countValue {
            guard let c = v.intValue, countRange.contains(c) else {
                throw CalendarError.invalidArgument(parameter: "recurrence.count", reason: "must be an integer from \(countRange.lowerBound) to \(countRange.upperBound) (total number of occurrences, including the first).")
            }
            end = .count(c)
        }

        return RecurrenceSpec(frequency: frequency, interval: interval, daysOfWeek: days, end: end)
    }

    var summary: RecurrenceSummary {
        RecurrenceSummary(
            frequency: frequency, interval: interval,
            daysOfWeek: daysOfWeek.map { .init(day: $0, weekNumber: 0) },
            end: end
        )
    }
}

/// Framework-independent description of a recurrence rule (built from `RecurrenceSpec` or from an
/// `EKRecurrenceRule`), used for the create result and the detail output.
struct RecurrenceSummary: Sendable, Equatable {
    struct Day: Sendable, Equatable {
        let day: RecurrenceWeekday
        /// 0 = every such weekday; 1…5 / -1…-5 = nth / nth-from-last in the month or year.
        let weekNumber: Int
    }

    /// nil = a frequency this server does not know.
    var frequency: RecurrenceFrequency?
    var interval: Int
    var daysOfWeek: [Day] = []
    var daysOfMonth: [Int] = []
    var monthsOfYear: [Int] = []
    var setPositions: [Int] = []
    var end: RecurrenceEnd = .never

    func describe(timeZone: TimeZone = .current) -> String {
        let n = max(interval, 1)
        var text: String
        switch frequency {
        case .daily: text = n == 1 ? "Daily" : "Every \(n) days"
        case .weekly: text = n == 1 ? "Weekly" : "Every \(n) weeks"
        case .monthly: text = n == 1 ? "Monthly" : "Every \(n) months"
        case .yearly: text = n == 1 ? "Yearly" : "Every \(n) years"
        case nil: text = "Recurring (custom rule)"
        }
        if !monthsOfYear.isEmpty {
            let months = monthsOfYear.compactMap { (1...12).contains($0) ? Self.monthNames[$0 - 1] : nil }
            if !months.isEmpty { text += " in \(months.joined(separator: ", "))" }
        }
        if !daysOfMonth.isEmpty {
            text += " on day \(daysOfMonth.map { $0 < 0 ? "\(Self.ordinal(-$0)) from last" : String($0) }.joined(separator: ", "))"
        }
        if !daysOfWeek.isEmpty {
            let days = daysOfWeek.map { d -> String in
                switch d.weekNumber {
                case 0: return d.day.shortName
                case -1: return "last \(d.day.shortName)"
                case let w where w < 0: return "\(Self.ordinal(-w))-to-last \(d.day.shortName)"
                default: return "\(Self.ordinal(d.weekNumber)) \(d.day.shortName)"
                }
            }
            text += " on \(days.joined(separator: ", "))"
        }
        if !setPositions.isEmpty {
            text += " (positions \(setPositions.map(String.init).joined(separator: ", ")))"
        }
        switch end {
        case .never: break
        case .until(let date): text += ", until \(DateFormatting.dateOnly(date, timeZone: timeZone))"
        case .count(let c): text += c == 1 ? ", once" : ", \(c) times"
        }
        return text
    }

    /// Fixed English abbreviations so output does not depend on the process locale.
    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch (n % 10, n % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }
}
