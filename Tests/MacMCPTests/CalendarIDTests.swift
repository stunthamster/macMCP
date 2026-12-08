import Foundation
@testable import MacMCP
import Testing

@Suite("Calendar: occurrence IDs, matching, spans, ordering")
struct CalendarIDTests {
    // MARK: ID encoding

    @Test("IDs round-trip for varied identifiers and starts", arguments: [
        ("ABC-123:XYZ", Int64(1_773_583_200)),
        ("6F1C3A2E-0000-4C4C-9C9C-000000000001:040000008200E00074C5B7101A82E008", Int64(0)),
        ("cal/uid@example.com+tag=1_2.3", Int64(-86_400)),
        ("Café ☕️ event", Int64(4_102_444_800)),
        ("A", Int64(1)),
    ])
    func roundTrip(identifier: String, seconds: Int64) throws {
        let id = EventOccurrenceID(eventIdentifier: identifier, startSeconds: seconds)
        let encoded = id.encoded
        #expect(encoded.hasPrefix("ev1."))
        #expect(encoded.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.").contains($0) })
        let decoded = try EventOccurrenceID.decode(encoded)
        #expect(decoded == id)
        #expect(decoded.occurrenceStart == Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    @Test("Start is truncated to whole seconds, rounding down")
    func truncation() {
        #expect(EventOccurrenceID.seconds(Date(timeIntervalSince1970: 100.9)) == 100)
        #expect(EventOccurrenceID.seconds(Date(timeIntervalSince1970: -0.5)) == -1)
        let id = EventOccurrenceID(eventIdentifier: "X", occurrenceStart: Date(timeIntervalSince1970: 1234.999))
        #expect(id.startSeconds == 1234)
    }

    @Test("encode returns nil without an identifier or start")
    func encodeNil() {
        #expect(EventOccurrenceID.encode(eventIdentifier: nil, start: Date()) == nil)
        #expect(EventOccurrenceID.encode(eventIdentifier: "", start: Date()) == nil)
        #expect(EventOccurrenceID.encode(eventIdentifier: "X", start: nil) == nil)
        #expect(EventOccurrenceID.encode(eventIdentifier: String(repeating: "x", count: 401), start: Date()) == nil)
    }

    @Test("Malformed, legacy and non-canonical IDs are rejected", arguments: [
        "",
        "ABC-123-DEF",                       // legacy calendarItemIdentifier
        "6F1C3A2E-0000-4C4C-9C9C-000000000001:XYZ",
        "ev1",
        "ev1.",
        "ev1..1",
        "ev1.QUJD",
        "ev1.QUJD.",
        "ev2.QUJD.1",
        "EV1.QUJD.1",
        "ev1.QUJD.1.2",
        "ev1.QUJD.01",                       // leading zero
        "ev1.QUJD.-0",
        "ev1.QUJD.+1",
        "ev1.QUJD.1e3",
        "ev1.QUJD.1234567890123",            // 13 digits
        "ev1.QUJD=.1",                       // padding
        "ev1.QU JD.1",
        "ev1.QUJD.1\n",
        "ev1.QUJD.1 ",
        "ev1.QU+D.1",                        // base64 (not base64url) alphabet
        "ev1.QU/D.1",
        "ev1.QR.1",                          // non-canonical tail bits ("QQ" is canonical for "A")
        "ev1.Q.1",                           // impossible base64 length
        "ev1.AEFC.1",                        // decodes to a NUL control character
        "ev1._w.1",                          // decodes to invalid UTF-8 (0xFF)
    ])
    func rejects(value: String) {
        #expect(throws: CalendarError.invalidEventID(parameter: "event_id")) {
            try EventOccurrenceID.decode(value)
        }
    }

    @Test("Canonical short ID decodes")
    func canonicalShort() throws {
        let id = try EventOccurrenceID.decode("ev1.QQ.1")
        #expect(id.eventIdentifier == "A")
        #expect(id.startSeconds == 1)
    }

    @Test("Overlong IDs are rejected")
    func overlong() {
        let long = "ev1." + String(repeating: "A", count: 700) + ".1"
        #expect(throws: CalendarError.self) { try EventOccurrenceID.decode(long) }
    }

    // MARK: Occurrence matching

    let t0 = Date(timeIntervalSince1970: 1_773_583_200) // a Sunday-ish instant; value is arbitrary
    let week: TimeInterval = 7 * 86_400

    func candidate(_ eid: String?, item: String? = "ITEM", start: Date, original: Date? = nil) -> OccurrenceCandidate {
        OccurrenceCandidate(eventIdentifier: eid, calendarItemIdentifier: item, start: start, occurrenceDate: original ?? start)
    }

    @Test("Matches the occurrence with the encoded start, not the first one")
    func matchesExactOccurrence() {
        let candidates = [
            candidate("S", start: t0),
            candidate("S", start: t0 + week),
            candidate("S", start: t0 + 2 * week),
        ]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0 + week)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .found(1))
    }

    @Test("Sub-second differences in EventKit dates still match")
    func subSecond() {
        let candidates = [candidate("S", start: t0 + 0.4)]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .found(0))
    }

    @Test("Other series at the same time are ignored")
    func otherSeries() {
        let candidates = [
            candidate("OTHER", item: "OTHER-ITEM", start: t0),
            candidate("S", start: t0),
        ]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .found(1))
    }

    @Test("Detached occurrence: found by its current start")
    func detachedByStart() {
        let moved = t0 + week + 3600
        let candidates = [
            candidate("S", start: t0),
            candidate("S", start: moved, original: t0 + week),
        ]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: moved)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .found(1))
    }

    @Test("Detached occurrence moved after listing: found by its original occurrence date")
    func detachedByOriginal() {
        let candidates = [
            candidate("S", start: t0),
            candidate("S", start: t0 + week + 7200, original: t0 + week),
        ]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0 + week)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .found(1))
    }

    @Test("Detached occurrence with a different event identifier is matched via the series item ID")
    func detachedDifferentIdentifier() {
        let candidates = [candidate("S/RID=123", item: "ITEM", start: t0 + week)]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0 + week)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .found(0))
    }

    @Test("A start match wins over an original-date match")
    func startWins() {
        let candidates = [
            candidate("S", start: t0 + 3600, original: t0),  // moved away from t0
            candidate("S", start: t0, original: t0 - week),  // moved onto t0
        ]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .found(1))
    }

    @Test("No occurrence at that start: not found (never falls back to the first occurrence)")
    func notFound() {
        let candidates = [candidate("S", start: t0), candidate("S", start: t0 + week)]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0 + 3 * 86_400)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .notFound)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: []) == .notFound)
    }

    @Test("Two occurrences at the same start are ambiguous")
    func ambiguous() {
        let candidates = [candidate("S", start: t0), candidate("S", start: t0, original: t0 - week)]
        let id = EventOccurrenceID(eventIdentifier: "S", occurrenceStart: t0)
        #expect(OccurrenceMatcher.match(id, seriesItemIdentifier: "ITEM", candidates: candidates) == .ambiguous)
    }

    @Test("Search window brackets the occurrence")
    func window() {
        let w = OccurrenceMatcher.searchWindow(around: t0)
        #expect(w.start < t0)
        #expect(w.end > t0)
    }

    // MARK: Spans

    @Test("Span parsing is strict")
    func spans() throws {
        #expect(try EventSpan.parse(nil, parameter: "delete_span") == .this)
        #expect(try EventSpan.parse("this", parameter: "delete_span") == .this)
        #expect(try EventSpan.parse("future", parameter: "delete_span") == .future)
        for bad in ["all", "This", "FUTURE", "", " this", "everything", "series"] {
            #expect(throws: CalendarError.self) { try EventSpan.parse(bad, parameter: "update_span") }
        }
        do {
            _ = try EventSpan.parse("all", parameter: "delete_span")
            Issue.record("'all' accepted")
        } catch let error as CalendarError {
            #expect(error.description.contains("'all' is not supported"))
            #expect(error.description.contains("delete_span"))
        }
    }

    // MARK: Ordering

    func event(_ title: String, _ start: Date, allDay: Bool = false, id: String? = nil) -> CalendarEvent {
        CalendarEvent(id: id ?? title, title: title, calendarTitle: "Cal", start: start, end: start + 3600, isAllDay: allDay)
    }

    @Test("Events are sorted before the limit is applied")
    func sortThenLimit() {
        let events = [
            event("E", t0 + 5000), event("A", t0 + 100), event("D", t0 + 4000),
            event("B", t0 + 200), event("C", t0 + 3000),
        ]
        let (shown, total) = EventOrdering.sortAndLimit(events, limit: 2)
        #expect(total == 5)
        #expect(shown.map(\.title) == ["A", "B"])
        let (all, _) = EventOrdering.sortAndLimit(events, limit: 50)
        #expect(all.map(\.title) == ["A", "B", "C", "D", "E"])
    }

    @Test("Ties: all-day first, then title case-insensitively, then ID")
    func ties() {
        let events = [
            event("beta", t0), event("Alpha", t0), event("zulu", t0, allDay: true),
            event("alpha", t0, id: "0"),
        ]
        let (shown, _) = EventOrdering.sortAndLimit(events, limit: 10)
        #expect(shown.map(\.title) == ["zulu", "alpha", "Alpha", "beta"])
    }

    // MARK: Calendar names

    @Test("Calendar name lookup prefers exact match and reports ambiguity")
    func names() {
        let cals: [(id: String, title: String)] = [("1", "Work"), ("2", "work"), ("3", "Home"), ("4", "Home"), ("5", "Family")]
        #expect(CalendarNameResolver.resolve("Work", calendars: cals) == .found(id: "1"))
        #expect(CalendarNameResolver.resolve("work", calendars: cals) == .found(id: "2"))
        #expect(CalendarNameResolver.resolve("WORK", calendars: cals) == .ambiguous(count: 2))
        #expect(CalendarNameResolver.resolve("Home", calendars: cals) == .ambiguous(count: 2))
        #expect(CalendarNameResolver.resolve("family", calendars: cals) == .found(id: "5"))
        #expect(CalendarNameResolver.resolve("Nope", calendars: cals) == .notFound)
    }
}
