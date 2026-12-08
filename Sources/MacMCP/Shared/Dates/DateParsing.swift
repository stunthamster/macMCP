import Foundation

/// The result of parsing a date parameter supplied by the client.
struct ParsedDate: Sendable, Equatable {
    /// The absolute instant. For date-only input this is local midnight at the start of that day
    /// (in the time zone used for parsing).
    let date: Date
    /// True when the input was a bare calendar date such as `2026-03-15`.
    let isDateOnly: Bool
    /// True when the input carried an explicit `Z` or `±hh:mm` offset.
    let hasExplicitOffset: Bool
    /// The local time zone used for parsing (the `timeZone` argument of `parseDate`). Offset-less and
    /// date-only input was interpreted in it; inputs with an explicit offset were not, but
    /// `dateComponents()` still reports them in this zone.
    let timeZone: TimeZone

    /// Calendar components for the value, in `timeZone` (or the given zone).
    /// Date-only values yield only year/month/day (suitable for all-day items, e.g.
    /// `EKReminder.dueDateComponents` without a time); others yield year…second.
    func dateComponents(in zone: TimeZone? = nil) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? timeZone
        if isDateOnly {
            return calendar.dateComponents([.year, .month, .day], from: date)
        }
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }
}

extension InputValidation {
    /// Parse a client-supplied date.
    ///
    /// Accepted forms:
    /// - ISO 8601 with offset: `2026-03-15T14:00:00Z`, `2026-03-15T14:00:00+01:00`,
    ///   `2026-03-15T14:00:00.123+0100`, `2026-03-15T14:00+01` (fractional seconds optional)
    /// - Local date-time (no offset), interpreted in `timeZone`: `2026-03-15T14:00:00`, `2026-03-15T14:00`
    /// - Date only, interpreted as local midnight in `timeZone`: `2026-03-15`
    ///
    /// A space is accepted instead of `T`. Throws `ValidationError.invalidDate` otherwise
    /// (including impossible dates like `2026-02-30`).
    static func parseDate(_ value: String, parameter: String, timeZone: TimeZone = .current) throws -> ParsedDate {
        guard let parsed = DateParser(value, timeZone: timeZone)?.result else {
            throw ValidationError.invalidDate(parameter: parameter)
        }
        return parsed
    }

    /// Compatibility wrapper used by existing call sites: returns the parsed instant.
    /// Date-only and offset-less inputs are interpreted in the system time zone.
    static func validateAndParseDate(_ value: String, parameter: String) throws -> Date {
        try parseDate(value, parameter: parameter).date
    }
}

/// Strict hand-written ISO 8601 subset parser (no regex, no DateFormatter state).
private struct DateParser {
    let result: ParsedDate

    init?(_ value: String, timeZone: TimeZone) {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= 64 else { return nil }
        var i = 0

        func digits(_ count: Int) -> Int? {
            guard i + count <= bytes.count else { return nil }
            var n = 0
            for k in i..<(i + count) {
                let b = bytes[k]
                guard b >= 0x30, b <= 0x39 else { return nil }
                n = n * 10 + Int(b - 0x30)
            }
            i += count
            return n
        }
        func consume(_ chars: String) -> Bool {
            guard i < bytes.count, chars.utf8.contains(bytes[i]) else { return false }
            i += 1
            return true
        }
        var atEnd: Bool { i == bytes.count }

        guard let year = digits(4), consume("-"),
              let month = digits(2), consume("-"),
              let day = digits(2) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        guard year >= 1, (1...12).contains(month), day >= 1 else { return nil }
        // Validate the day against the month length (rejects 2026-02-30).
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let daysInMonth = calendar.range(of: .day, in: .month, for: firstOfMonth),
              daysInMonth.contains(day) else { return nil }

        if atEnd {
            calendar.timeZone = timeZone
            guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
            result = ParsedDate(date: date, isDateOnly: true, hasExplicitOffset: false, timeZone: timeZone)
            return
        }

        guard consume("Tt "), let hour = digits(2), consume(":"), let minute = digits(2) else { return nil }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }

        var second = 0
        var nanosecond = 0
        if consume(":") {
            guard let s = digits(2), (0...59).contains(s) else { return nil }
            second = s
            if consume(".,") {
                var fractionDigits = 0
                var fraction = 0
                while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 {
                    if fractionDigits < 9 {
                        fraction = fraction * 10 + Int(bytes[i] - 0x30)
                        fractionDigits += 1
                    }
                    i += 1
                }
                guard fractionDigits > 0 else { return nil }
                for _ in fractionDigits..<9 { fraction *= 10 }
                nanosecond = fraction
            }
        }

        var zone = timeZone
        var explicit = false
        if !atEnd {
            if consume("Zz") {
                zone = TimeZone(secondsFromGMT: 0)!
            } else if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") {
                let sign = bytes[i] == UInt8(ascii: "-") ? -1 : 1
                i += 1
                guard let oh = digits(2) else { return nil }
                var om = 0
                if !atEnd {
                    _ = consume(":")
                    guard let m = digits(2) else { return nil }
                    om = m
                }
                guard oh <= 23, om <= 59,
                      let tz = TimeZone(secondsFromGMT: sign * (oh * 3600 + om * 60)) else { return nil }
                zone = tz
            } else {
                return nil
            }
            explicit = true
            guard atEnd else { return nil }
        }

        calendar.timeZone = zone
        let components = DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second, nanosecond: nanosecond
        )
        guard let date = calendar.date(from: components) else { return nil }
        result = ParsedDate(date: date, isDateOnly: false, hasExplicitOffset: explicit, timeZone: timeZone)
    }
}
