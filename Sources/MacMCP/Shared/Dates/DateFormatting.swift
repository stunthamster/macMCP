import Foundation

/// Formats dates for tool output in the user's local time.
enum DateFormatting {
    /// Local date-time with numeric offset, e.g. `2026-03-15T14:00:00+01:00` (never `Z`).
    /// Fractional seconds are dropped.
    static func dateTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        ) + utcOffset(timeZone, at: date)
    }

    /// Calendar date in the given zone, e.g. `2026-03-15`. Use for all-day items.
    static func dateOnly(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Calendar date from components (e.g. a floating/all-day `dueDateComponents`).
    /// Returns nil if year, month or day is missing.
    static func dateOnly(_ components: DateComponents) -> String? {
        guard let y = components.year, let m = components.month, let d = components.day else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Numeric UTC offset of `timeZone` at `date`, e.g. `+01:00`, `-04:00`, `+05:30`, `+00:00`.
    static func utcOffset(_ timeZone: TimeZone = .current, at date: Date = Date()) -> String {
        let seconds = timeZone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        return String(format: "%@%02d:%02d", sign, minutes / 60, minutes % 60)
    }
}

/// Drop-in replacement for the `ISO8601DateFormatter` the EventKit stores used to hold, so their
/// `dateFormatter.string(from:)` call sites emit local time with offset instead of UTC.
struct LocalDateTimeFormatter: Sendable {
    /// nil = the system time zone at the moment of formatting.
    var timeZone: TimeZone? = nil

    func string(from date: Date) -> String {
        DateFormatting.dateTime(date, timeZone: timeZone ?? .current)
    }
}
