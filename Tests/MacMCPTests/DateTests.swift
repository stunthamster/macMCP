import Foundation
@testable import MacMCP
import Testing

@Suite("Date parsing and formatting")
struct DateTests {
    let berlin = TimeZone(identifier: "Europe/Berlin")!   // +01:00 in March before DST, +02:00 in summer
    let newYork = TimeZone(identifier: "America/New_York")!
    let kolkata = TimeZone(identifier: "Asia/Kolkata")!   // +05:30, no DST
    let utc = TimeZone(identifier: "UTC")!

    /// Build an instant from UTC components.
    func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0, ns: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        return cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s, nanosecond: ns))!
    }

    // MARK: Parsing

    @Test("Full ISO 8601 with Z")
    func zulu() throws {
        let p = try InputValidation.parseDate("2026-03-15T14:00:00Z", parameter: "d", timeZone: berlin)
        #expect(p.date == utcDate(2026, 3, 15, 14))
        #expect(!p.isDateOnly)
        #expect(p.hasExplicitOffset)
    }

    @Test("Full ISO 8601 with numeric offsets, with and without colon")
    func offsets() throws {
        #expect(try InputValidation.parseDate("2026-03-15T14:00:00+01:00", parameter: "d").date == utcDate(2026, 3, 15, 13))
        #expect(try InputValidation.parseDate("2026-03-15T14:00:00-0500", parameter: "d").date == utcDate(2026, 3, 15, 19))
        #expect(try InputValidation.parseDate("2026-03-15T14:00:00+05:30", parameter: "d").date == utcDate(2026, 3, 15, 8, 30))
        #expect(try InputValidation.parseDate("2026-03-15T14:00+01", parameter: "d").date == utcDate(2026, 3, 15, 13))
    }

    @Test("Fractional seconds are accepted")
    func fractional() throws {
        let p = try InputValidation.parseDate("2026-03-15T14:00:00.250Z", parameter: "d")
        #expect(abs(p.date.timeIntervalSince(utcDate(2026, 3, 15, 14)) - 0.25) < 0.0001)
        let q = try InputValidation.parseDate("2026-03-15T14:00:00.123456+01:00", parameter: "d")
        #expect(abs(q.date.timeIntervalSince(utcDate(2026, 3, 15, 13)) - 0.123456) < 0.000001)
    }

    @Test("Local date-time without offset uses the given time zone")
    func localDateTime() throws {
        let p = try InputValidation.parseDate("2026-03-15T14:00:00", parameter: "d", timeZone: berlin)
        #expect(p.date == utcDate(2026, 3, 15, 13))
        #expect(!p.isDateOnly)
        #expect(!p.hasExplicitOffset)

        let q = try InputValidation.parseDate("2026-07-01T09:30", parameter: "d", timeZone: newYork)
        #expect(q.date == utcDate(2026, 7, 1, 13, 30)) // EDT = -04:00

        let r = try InputValidation.parseDate("2026-03-15 14:00", parameter: "d", timeZone: kolkata)
        #expect(r.date == utcDate(2026, 3, 15, 8, 30))
    }

    @Test("Date-only is local midnight and flagged as date-only")
    func dateOnly() throws {
        let p = try InputValidation.parseDate("2026-03-15", parameter: "d", timeZone: berlin)
        #expect(p.isDateOnly)
        #expect(p.date == utcDate(2026, 3, 14, 23)) // local midnight, not UTC midnight
        let comps = p.dateComponents()
        #expect(comps.year == 2026 && comps.month == 3 && comps.day == 15)
        #expect(comps.hour == nil)

        let ny = try InputValidation.parseDate("2026-03-15", parameter: "d", timeZone: newYork)
        #expect(ny.date == utcDate(2026, 3, 15, 4)) // EDT started 2026-03-08
        #expect(DateFormatting.dateOnly(ny.date, timeZone: newYork) == "2026-03-15")
    }

    @Test("Explicit-offset input reports components in the parsing time zone")
    func componentsForOffsetInput() throws {
        let p = try InputValidation.parseDate("2026-03-15T23:30:00Z", parameter: "d", timeZone: berlin)
        let c = p.dateComponents()
        #expect(c.day == 16 && c.hour == 0 && c.minute == 30)
    }

    @Test("Compatibility wrapper returns the same instant")
    func wrapper() throws {
        let a = try InputValidation.validateAndParseDate("2026-03-15T14:00:00", parameter: "d")
        let b = try InputValidation.parseDate("2026-03-15T14:00:00", parameter: "d", timeZone: .current).date
        #expect(a == b)
    }

    @Test("Invalid inputs throw invalidDate naming the parameter",
          arguments: [
              "", "2026-02-30", "2026-13-01", "2026-00-10", "2026-03-32", "15/03/2026", "2026-3-15",
              "2026-03-15T25:00", "2026-03-15T14:60", "2026-03-15T14:00:61", "2026-03-15T14",
              "2026-03-15T14:00:00+5", "2026-03-15T14:00:00 Z", "2026-03-15T14:00:00Zjunk",
              "2026-03-15T14:00:00.", "tomorrow", "2026-03-15\n", "0000-01-01",
          ])
    func invalid(_ input: String) {
        do {
            _ = try InputValidation.parseDate(input, parameter: "due_date", timeZone: berlin)
            Issue.record("expected failure for \(input.debugDescription)")
        } catch let error as InputValidation.ValidationError {
            guard case .invalidDate(let parameter) = error else {
                Issue.record("wrong error \(error)")
                return
            }
            #expect(parameter == "due_date")
            #expect(error.description.contains("not a valid date"))
        } catch {
            Issue.record("unexpected error type \(error)")
        }
    }

    @Test("Leap day is valid in leap years only")
    func leapDay() throws {
        #expect(throws: InputValidation.ValidationError.self) {
            try InputValidation.parseDate("2026-02-29", parameter: "d")
        }
        _ = try InputValidation.parseDate("2028-02-29", parameter: "d")
    }

    // MARK: Formatting

    @Test("dateTime emits local time with numeric offset")
    func formatDateTime() {
        let instant = utcDate(2026, 3, 15, 13)
        #expect(DateFormatting.dateTime(instant, timeZone: berlin) == "2026-03-15T14:00:00+01:00")
        #expect(DateFormatting.dateTime(utcDate(2026, 7, 1, 12), timeZone: berlin) == "2026-07-01T14:00:00+02:00")
        #expect(DateFormatting.dateTime(instant, timeZone: newYork) == "2026-03-15T09:00:00-04:00")
        #expect(DateFormatting.dateTime(instant, timeZone: kolkata) == "2026-03-15T18:30:00+05:30")
        #expect(DateFormatting.dateTime(instant, timeZone: utc) == "2026-03-15T13:00:00+00:00")
    }

    @Test("dateOnly formats the local calendar day")
    func formatDateOnly() {
        let lateUTC = utcDate(2026, 3, 15, 23, 30)
        #expect(DateFormatting.dateOnly(lateUTC, timeZone: berlin) == "2026-03-16")
        #expect(DateFormatting.dateOnly(lateUTC, timeZone: newYork) == "2026-03-15")
        #expect(DateFormatting.dateOnly(DateComponents(year: 2026, month: 3, day: 5)) == "2026-03-05")
        #expect(DateFormatting.dateOnly(DateComponents(year: 2026, month: 3)) == nil)
    }

    @Test("utcOffset")
    func offsetString() {
        #expect(DateFormatting.utcOffset(kolkata) == "+05:30")
        #expect(DateFormatting.utcOffset(utc) == "+00:00")
        #expect(DateFormatting.utcOffset(newYork, at: utcDate(2026, 1, 15)) == "-05:00")
    }

    @Test("Formatted output parses back to the same instant")
    func roundTrip() throws {
        let instant = utcDate(2026, 10, 25, 0, 45, 7) // around the EU DST change
        for tz in [berlin, newYork, kolkata, utc] {
            let s = DateFormatting.dateTime(instant, timeZone: tz)
            #expect(try InputValidation.parseDate(s, parameter: "d").date == instant)
        }
    }
}
