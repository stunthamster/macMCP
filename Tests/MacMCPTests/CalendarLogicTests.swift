import Foundation
import MCP
@testable import MacMCP
import Testing

@Suite("Calendar: timing maths, recurrence and request validation")
struct CalendarLogicTests {
    let berlin = TimeZone(identifier: "Europe/Berlin")!      // DST starts 2026-03-29 02:00 → 03:00
    let newYork = TimeZone(identifier: "America/New_York")!  // DST ends 2026-11-01 02:00 → 01:00

    func p(_ s: String, _ tz: TimeZone) throws -> ParsedDate {
        try InputValidation.parseDate(s, parameter: "d", timeZone: tz)
    }

    func cal(_ tz: TimeZone) -> Calendar { EventTimingLogic.gregorian(tz) }

    func fmt(_ d: Date, _ tz: TimeZone) -> String { DateFormatting.dateTime(d, timeZone: tz) }

    // MARK: Create timing

    @Test("Date-only start creates a one-day all-day event (start midnight, end 23:59:59 same day)")
    func allDayOneDay() throws {
        let t = try EventTimingLogic.forCreate(start: p("2026-03-15", berlin), end: nil, isAllDay: nil, calendar: cal(berlin))
        #expect(t.isAllDay)
        #expect(fmt(t.start, berlin) == "2026-03-15T00:00:00+01:00")
        #expect(fmt(t.end, berlin) == "2026-03-15T23:59:59+01:00")
        #expect(EventTimingLogic.allDayDayCount(start: t.start, end: t.end, calendar: cal(berlin)) == 1)
    }

    @Test("All-day event on the spring-forward day is still exactly one day")
    func allDayOnDSTDay() throws {
        let t = try EventTimingLogic.forCreate(start: p("2026-03-29", berlin), end: nil, isAllDay: true, calendar: cal(berlin))
        #expect(fmt(t.start, berlin) == "2026-03-29T00:00:00+01:00")
        #expect(fmt(t.end, berlin) == "2026-03-29T23:59:59+02:00")
        #expect(t.end.timeIntervalSince(t.start) == 23 * 3600 - 1)
        #expect(EventTimingLogic.allDayDayCount(start: t.start, end: t.end, calendar: cal(berlin)) == 1)
    }

    @Test("Multi-day all-day across a DST change: end_date is the inclusive last day")
    func allDayAcrossDST() throws {
        let t = try EventTimingLogic.forCreate(start: p("2026-03-28", berlin), end: p("2026-03-30", berlin), isAllDay: nil, calendar: cal(berlin))
        #expect(fmt(t.start, berlin) == "2026-03-28T00:00:00+01:00")
        #expect(fmt(t.end, berlin) == "2026-03-30T23:59:59+02:00")
        #expect(EventTimingLogic.allDayDayCount(start: t.start, end: t.end, calendar: cal(berlin)) == 3)
        let ny = try EventTimingLogic.forCreate(start: p("2026-11-01", newYork), end: nil, isAllDay: nil, calendar: cal(newYork))
        #expect(ny.end.timeIntervalSince(ny.start) == 25 * 3600 - 1)
        #expect(EventTimingLogic.allDayDayCount(start: ny.start, end: ny.end, calendar: cal(newYork)) == 1)
    }

    @Test("Last-day maths accepts both EventKit all-day end conventions")
    func lastDayConventions() throws {
        let c = cal(berlin)
        let start = try p("2026-03-29", berlin).date
        let nextMidnight = try p("2026-03-30", berlin).date
        for end in [start, nextMidnight, nextMidnight - 1] {
            #expect(DateFormatting.dateOnly(EventTimingLogic.allDayLastDay(start: start, end: end, calendar: c), timeZone: berlin) == "2026-03-29")
            #expect(EventTimingLogic.allDayDayCount(start: start, end: end, calendar: c) == 1)
        }
    }

    @Test("is_all_day true with a timed start uses that day; false with a date-only start is rejected")
    func allDayFlags() throws {
        let t = try EventTimingLogic.forCreate(start: p("2026-03-15T14:00", berlin), end: nil, isAllDay: true, calendar: cal(berlin))
        #expect(t.isAllDay)
        #expect(fmt(t.start, berlin) == "2026-03-15T00:00:00+01:00")
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.forCreate(start: p("2026-03-15", berlin), end: nil, isAllDay: false, calendar: cal(berlin))
        }
    }

    @Test("Timed: default one hour; end must be after start")
    func timedCreate() throws {
        let t = try EventTimingLogic.forCreate(start: p("2026-03-15T14:00", berlin), end: nil, isAllDay: nil, calendar: cal(berlin))
        #expect(!t.isAllDay)
        #expect(t.end.timeIntervalSince(t.start) == 3600)
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.forCreate(start: p("2026-03-15T14:00", berlin), end: p("2026-03-15T14:00", berlin), isAllDay: nil, calendar: cal(berlin))
        }
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.forCreate(start: p("2026-03-15T14:00", berlin), end: p("2026-03-15T13:00", berlin), isAllDay: nil, calendar: cal(berlin))
        }
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.forCreate(start: p("2026-03-15", berlin), end: p("2026-03-14", berlin), isAllDay: nil, calendar: cal(berlin))
        }
    }

    // MARK: Update timing

    @Test("Moving a timed event keeps its duration, also across DST")
    func preserveTimedDuration() throws {
        let existing = EventTiming(start: try p("2026-03-28T10:00", berlin).date, end: try p("2026-03-28T11:30", berlin).date, isAllDay: false)
        let t = try EventTimingLogic.forUpdate(existing: existing, start: p("2026-03-29T10:00", berlin), end: nil, isAllDay: nil, calendar: cal(berlin))
        #expect(fmt(t.start, berlin) == "2026-03-29T10:00:00+02:00")
        #expect(fmt(t.end, berlin) == "2026-03-29T11:30:00+02:00")
        #expect(!t.isAllDay)
    }

    @Test("Moving an all-day event keeps its number of days, also across DST")
    func preserveAllDaySpan() throws {
        let c = cal(berlin)
        let existing = EventTimingLogic.allDayTiming(firstDay: try p("2026-03-20", berlin).date, lastDay: try p("2026-03-22", berlin).date, calendar: c)
        let t = try EventTimingLogic.forUpdate(existing: existing, start: p("2026-03-28", berlin), end: nil, isAllDay: nil, calendar: c)
        #expect(t.isAllDay)
        #expect(fmt(t.start, berlin) == "2026-03-28T00:00:00+01:00")
        #expect(fmt(t.end, berlin) == "2026-03-30T23:59:59+02:00")
        // Also when EventKit reported the old end as the following midnight.
        let midnightEnd = EventTiming(start: existing.start, end: try p("2026-03-23", berlin).date, isAllDay: true)
        let t2 = try EventTimingLogic.forUpdate(existing: midnightEnd, start: p("2026-03-28", berlin), end: nil, isAllDay: nil, calendar: c)
        #expect(t2 == t)
    }

    @Test("Only end_date: must stay after the current start")
    func endOnly() throws {
        let existing = EventTiming(start: try p("2026-03-15T14:00", berlin).date, end: try p("2026-03-15T15:00", berlin).date, isAllDay: false)
        let t = try EventTimingLogic.forUpdate(existing: existing, start: nil, end: p("2026-03-15T16:00", berlin), isAllDay: nil, calendar: cal(berlin))
        #expect(t.start == existing.start)
        #expect(fmt(t.end, berlin) == "2026-03-15T16:00:00+01:00")
        do {
            _ = try EventTimingLogic.forUpdate(existing: existing, start: nil, end: p("2026-03-15T13:00", berlin), isAllDay: nil, calendar: cal(berlin))
            Issue.record("end before start accepted")
        } catch let error as CalendarError {
            #expect(error.description.contains("2026-03-15T14:00:00+01:00"))
        }
    }

    @Test("Converting between timed and all-day")
    func conversions() throws {
        let c = cal(berlin)
        let late = EventTiming(start: try p("2026-03-15T23:00", berlin).date, end: try p("2026-03-16T01:00", berlin).date, isAllDay: false)
        // Timed → all-day via is_all_day: covers both touched days.
        let a = try EventTimingLogic.forUpdate(existing: late, start: nil, end: nil, isAllDay: true, calendar: c)
        #expect(a.isAllDay)
        #expect(EventTimingLogic.allDayDayCount(start: a.start, end: a.end, calendar: c) == 2)
        // Timed → all-day via date-only start: one day.
        let b = try EventTimingLogic.forUpdate(existing: late, start: p("2026-03-20", berlin), end: nil, isAllDay: nil, calendar: c)
        #expect(b.isAllDay)
        #expect(EventTimingLogic.allDayDayCount(start: b.start, end: b.end, calendar: c) == 1)
        // All-day → timed needs a start with a time.
        let allDay = EventTimingLogic.allDayTiming(firstDay: try p("2026-03-15", berlin).date, lastDay: try p("2026-03-15", berlin).date, calendar: c)
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.forUpdate(existing: allDay, start: nil, end: nil, isAllDay: false, calendar: c)
        }
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.forUpdate(existing: allDay, start: p("2026-03-16", berlin), end: nil, isAllDay: false, calendar: c)
        }
        let timed = try EventTimingLogic.forUpdate(existing: allDay, start: p("2026-03-16T09:00", berlin), end: nil, isAllDay: nil, calendar: c)
        #expect(!timed.isAllDay)
        #expect(timed.end.timeIntervalSince(timed.start) == 3600)
    }

    // MARK: Query ranges

    @Test("Query range: date-only end includes the day; at most 90 days")
    func queryRange() throws {
        let c = cal(berlin)
        let r = try EventTimingLogic.queryRange(start: p("2026-03-15", berlin), end: p("2026-03-15", berlin), calendar: c)
        #expect(fmt(r.start, berlin) == "2026-03-15T00:00:00+01:00")
        #expect(fmt(r.end, berlin) == "2026-03-16T00:00:00+01:00")
        _ = try EventTimingLogic.queryRange(start: p("2026-03-01", berlin), end: p("2026-05-29", berlin), calendar: c)
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.queryRange(start: p("2026-03-01", berlin), end: p("2026-05-30", berlin), calendar: c)
        }
        #expect(throws: CalendarError.self) {
            try EventTimingLogic.queryRange(start: p("2026-03-15T10:00", berlin), end: p("2026-03-15T09:00", berlin), calendar: c)
        }
    }

    // MARK: Recurrence

    func timing(_ s: String) throws -> EventTiming {
        try EventTimingLogic.forCreate(start: p(s, berlin), end: nil, isAllDay: nil, calendar: cal(berlin))
    }

    func recurrence(_ object: [String: Value], start: String = "2026-03-16T09:00") throws -> RecurrenceSpec {
        try RecurrenceSpec.parse(object, timing: timing(start), calendar: cal(berlin), timeZone: berlin)
    }

    @Test("Valid weekly rule with days and count")
    func weekly() throws {
        // 2026-03-16 is a Monday.
        let r = try recurrence(["frequency": "weekly", "days_of_week": ["wednesday", "monday"], "count": 10])
        #expect(r.frequency == .weekly)
        #expect(r.interval == 1)
        #expect(r.daysOfWeek == [.monday, .wednesday])
        #expect(r.end == .count(10))
        #expect(r.summary.describe(timeZone: berlin) == "Weekly on Mon, Wed, 10 times")
    }

    @Test("until is the inclusive last day")
    func until() throws {
        let r = try recurrence(["frequency": "daily", "interval": 2, "until": "2026-06-30"])
        guard case .until(let date) = r.end else { Issue.record("no until"); return }
        #expect(fmt(date, berlin) == "2026-06-30T23:59:59+02:00")
        #expect(r.summary.describe(timeZone: berlin) == "Every 2 days, until 2026-06-30")
        let same = try recurrence(["frequency": "daily", "until": "2026-03-16"])
        #expect(same.end != .never)
    }

    @Test("Invalid recurrence parameters are rejected", arguments: [
        [:] as [String: Value],
        ["frequency": "hourly"],
        ["frequency": "Weekly"],
        ["frequency": 1],
        ["frequency": "daily", "interval": 0],
        ["frequency": "daily", "interval": 100],
        ["frequency": "daily", "interval": "two"],
        ["frequency": "daily", "days_of_week": ["monday"]],
        ["frequency": "monthly", "days_of_week": ["monday"]],
        ["frequency": "weekly", "days_of_week": []],
        ["frequency": "weekly", "days_of_week": "monday"],
        ["frequency": "weekly", "days_of_week": ["mon"]],
        ["frequency": "weekly", "days_of_week": ["monday", "monday"]],
        ["frequency": "weekly", "days_of_week": ["tuesday"]],          // excludes start weekday (Monday)
        ["frequency": "daily", "until": "2026-06-30", "count": 3],
        ["frequency": "daily", "until": "2026-03-15"],                  // before start
        ["frequency": "daily", "until": "next month"],
        ["frequency": "daily", "count": 0],
        ["frequency": "daily", "count": 1000],
        ["frequency": "daily", "byday": "MO"],                          // unknown key
    ])
    func invalidRecurrence(object: [String: Value]) {
        #expect(throws: CalendarError.self) { try recurrence(object) }
    }

    @Test("Recurrence descriptions cover intervals, positions and ends")
    func describe() {
        #expect(RecurrenceSummary(frequency: .weekly, interval: 2).describe() == "Every 2 weeks")
        #expect(RecurrenceSummary(frequency: .monthly, interval: 1, daysOfMonth: [15]).describe() == "Monthly on day 15")
        #expect(RecurrenceSummary(frequency: .monthly, interval: 1, daysOfWeek: [.init(day: .tuesday, weekNumber: 2)]).describe() == "Monthly on 2nd Tue")
        #expect(RecurrenceSummary(frequency: .monthly, interval: 1, daysOfWeek: [.init(day: .friday, weekNumber: -1)]).describe() == "Monthly on last Fri")
        #expect(RecurrenceSummary(frequency: .yearly, interval: 1, monthsOfYear: [3], end: .count(1)).describe() == "Yearly in Mar, once")
        #expect(RecurrenceSummary(frequency: nil, interval: 1).describe() == "Recurring (custom rule)")
        #expect(RecurrenceSummary.ordinal(11) == "11th")
        #expect(RecurrenceSummary.ordinal(22) == "22nd")
    }

    // MARK: Requests

    @Test("Create: recurrence, URL, alert and availability are validated end to end")
    func createRequest() throws {
        let r = try CreateEventRequest.parse([
            "title": "Standup", "start_date": "2026-03-16T09:00", "end_date": "2026-03-16T09:15",
            "url": "https://example.com/meet", "alert_minutes": 10, "availability": "tentative",
            "recurrence": ["frequency": "weekly", "days_of_week": ["monday", "thursday"], "until": "2026-06-30"],
        ], timeZone: berlin)
        #expect(r.recurrence?.daysOfWeek == [.monday, .thursday])
        #expect(r.alertMinutes == 10)
        #expect(r.availability == .tentative)
        #expect(r.url?.host == "example.com")
        #expect(!r.timing.isAllDay)

        let allDay = try CreateEventRequest.parse(["title": "Holiday", "start_date": "2026-03-16"], timeZone: berlin)
        #expect(allDay.timing.isAllDay)
        #expect(allDay.recurrence == nil)
    }

    @Test("Alert bounds on create and update")
    func alerts() throws {
        let base: [String: Value] = ["title": "x", "start_date": "2026-03-16T09:00"]
        for ok in [0, 15, 40_320] {
            var a = base; a["alert_minutes"] = .int(ok)
            #expect(try CreateEventRequest.parse(a, timeZone: berlin).alertMinutes == ok)
        }
        for bad: Value in [.int(-1), .int(-30), .int(40_321), .string("soon"), .double(1.5)] {
            var a = base; a["alert_minutes"] = bad
            #expect(throws: CalendarError.self) { try CreateEventRequest.parse(a, timeZone: berlin) }
        }
        let id = EventOccurrenceID(eventIdentifier: "S", startSeconds: 1).encoded
        #expect(try UpdateEventRequest.parse(["event_id": .string(id), "alert_minutes": -1], timeZone: berlin).alert == .clear)
        #expect(try UpdateEventRequest.parse(["event_id": .string(id), "alert_minutes": 30], timeZone: berlin).alert == .set(30))
        for bad in [-2, 40_321] {
            #expect(throws: CalendarError.self) {
                try UpdateEventRequest.parse(["event_id": .string(id), "alert_minutes": .int(bad)], timeZone: berlin)
            }
        }
    }

    @Test("Create rejects bad input")
    func createRejects() {
        let base: [String: Value] = ["title": "x", "start_date": "2026-03-16T09:00"]
        func with(_ key: String, _ value: Value) -> [String: Value] { var a = base; a[key] = value; return a }
        // Unknown parameter (typo) is not silently ignored.
        #expect(throws: CalendarError.self) { try CreateEventRequest.parse(with("all_day", true), timeZone: berlin) }
        #expect(throws: CalendarError.self) { try CreateEventRequest.parse(with("attendees", ["a@b.c"]), timeZone: berlin) }
        // Wrong types.
        #expect(throws: CalendarError.self) { try CreateEventRequest.parse(with("is_all_day", "yes"), timeZone: berlin) }
        #expect(throws: CalendarError.self) { try CreateEventRequest.parse(with("title", 5), timeZone: berlin) }
        // URL schemes.
        for url in ["javascript:alert(1)", "file:///etc/passwd", "ftp://example.com", "https://user:pw@example.com"] {
            #expect(throws: InputValidation.ValidationError.self) { try CreateEventRequest.parse(with("url", .string(url)), timeZone: berlin) }
        }
        // Empty title and bad availability use the precise error kinds.
        do {
            _ = try CreateEventRequest.parse(with("title", "   "), timeZone: berlin)
            Issue.record("blank title accepted")
        } catch let error as InputValidation.ValidationError {
            guard case .empty = error else { Issue.record("wrong error \(error)"); return }
        } catch { Issue.record("wrong error type") }
        do {
            _ = try CreateEventRequest.parse(with("availability", "Busy"), timeZone: berlin)
            Issue.record("bad availability accepted")
        } catch let error as InputValidation.ValidationError {
            guard case .invalidValue = error else { Issue.record("wrong error \(error)"); return }
        } catch { Issue.record("wrong error type") }
        // Both calendar selectors.
        var both = base; both["calendar_id"] = "A"; both["calendar_name"] = "Work"
        #expect(throws: CalendarError.self) { try CreateEventRequest.parse(both, timeZone: berlin) }
        // Missing required.
        #expect(throws: InputValidation.ValidationError.self) { try CreateEventRequest.parse(["title": "x"], timeZone: berlin) }
    }

    @Test("Update validation: ID, location, URL clearing, nothing to update, span")
    func updateRequest() throws {
        let id = EventOccurrenceID(eventIdentifier: "S", startSeconds: 1_773_583_200).encoded
        #expect(throws: CalendarError.nothingToUpdate) {
            try UpdateEventRequest.parse(["event_id": .string(id)], timeZone: berlin)
        }
        #expect(throws: CalendarError.nothingToUpdate) {
            try UpdateEventRequest.parse(["event_id": .string(id), "update_span": "future"], timeZone: berlin)
        }
        #expect(throws: CalendarError.invalidEventID(parameter: "event_id")) {
            try UpdateEventRequest.parse(["event_id": "6F1C3A2E-0000-4C4C-9C9C-000000000001", "title": "x"], timeZone: berlin)
        }
        #expect(throws: InputValidation.ValidationError.self) {
            try UpdateEventRequest.parse(["event_id": .string(id), "location": "Room\u{07}1"], timeZone: berlin)
        }
        #expect(throws: InputValidation.ValidationError.self) {
            try UpdateEventRequest.parse(["event_id": .string(id), "url": "data:text/html,hi"], timeZone: berlin)
        }
        #expect(throws: CalendarError.self) {
            try UpdateEventRequest.parse(["event_id": .string(id), "title": "x", "update_span": "all"], timeZone: berlin)
        }
        let cleared = try UpdateEventRequest.parse(["event_id": .string(id), "url": "", "location": "", "notes": ""], timeZone: berlin)
        #expect(cleared.url == .clear)
        #expect(cleared.location == .clear)
        #expect(cleared.notes == .clear)
        #expect(cleared.span == .this)
        #expect(cleared.fieldNames == ["location", "notes", "url"])
        let moved = try UpdateEventRequest.parse(["event_id": .string(id), "start_date": "2026-03-17T10:00", "update_span": "future"], timeZone: berlin)
        #expect(moved.span == .future)
        #expect(moved.changesTiming)
    }

    @Test("Delete and query request validation")
    func deleteAndQuery() throws {
        let id = EventOccurrenceID(eventIdentifier: "S", startSeconds: 5).encoded
        #expect(try DeleteEventRequest.parse(["event_id": .string(id)]).span == .this)
        #expect(try DeleteEventRequest.parse(["event_id": .string(id), "delete_span": "future"]).span == .future)
        #expect(throws: CalendarError.self) { try DeleteEventRequest.parse(["event_id": .string(id), "delete_span": "all"]) }
        #expect(throws: CalendarError.self) { try DeleteEventRequest.parse(["event_id": .string(id), "delete_span": "everything"]) }
        #expect(throws: CalendarError.self) { try DeleteEventRequest.parse(["event_id": .string(id), "span": "this"]) }

        let q = try EventQueryRequest.parse(["start_date": "2026-03-15", "end_date": "2026-03-15"], tool: "calendar_get_events", timeZone: berlin)
        #expect(q.limit == 50)
        #expect(q.end.timeIntervalSince(q.start) == 86_400)
        for bad in [0, 201] {
            #expect(throws: CalendarError.self) {
                try EventQueryRequest.parse(["start_date": "2026-03-15", "end_date": "2026-03-16", "limit": .int(bad)], tool: "calendar_get_events", timeZone: berlin)
            }
        }
        let s = try EventQueryRequest.parse(["query": "lunch", "start_date": "2026-03-15", "end_date": "2026-03-16", "limit": 200, "calendar_name": "Work"], tool: "calendar_search_events", timeZone: berlin)
        #expect(s.query == "lunch")
        #expect(s.limit == 200)
        #expect(s.calendar == .name("Work"))
        #expect(throws: InputValidation.ValidationError.self) {
            try EventQueryRequest.parse(["query": "  ", "start_date": "2026-03-15", "end_date": "2026-03-16"], tool: "calendar_search_events", timeZone: berlin)
        }
        // get_events has no query parameter.
        #expect(throws: CalendarError.self) {
            try EventQueryRequest.parse(["query": "x", "start_date": "2026-03-15", "end_date": "2026-03-16"], tool: "calendar_get_events", timeZone: berlin)
        }
    }
}
