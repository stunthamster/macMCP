import Foundation

/// Which occurrences of a recurring event a change applies to.
enum EventSpan: String, Sendable, CaseIterable {
    /// Only the identified occurrence.
    case this
    /// The identified occurrence and every later one in the series.
    case future

    /// Strict parse of `update_span` / `delete_span`. Absent = `.this`.
    /// "all" is rejected with an explanation (see report: whole-series operations are not offered).
    static func parse(_ value: String?, parameter: String) throws -> EventSpan {
        guard let value else { return .this }
        if let span = EventSpan(rawValue: value) { return span }
        if value == "all" {
            throw CalendarError.invalidArgument(parameter: parameter, reason: "'all' is not supported. Use 'this' (only this occurrence) or 'future' (this and all later occurrences). Using 'future' on the first occurrence of a series affects the whole series.")
        }
        throw CalendarError.invalidArgument(parameter: parameter, reason: "must be 'this' or 'future'.")
    }
}

/// Minimal facts about an EventKit event, so occurrence matching is testable without EventKit.
struct OccurrenceCandidate: Sendable, Equatable {
    let eventIdentifier: String?
    let calendarItemIdentifier: String?
    let start: Date
    /// EKEvent.occurrenceDate: the date the occurrence originally had in its series.
    let occurrenceDate: Date?
}

enum OccurrenceMatch: Equatable {
    case found(Int)
    case notFound
    case ambiguous
}

enum OccurrenceMatcher {
    /// Pick the occurrence an `EventOccurrenceID` refers to from events returned by a narrow
    /// date-window query.
    ///
    /// A candidate belongs to the series if its `eventIdentifier` equals the ID's, or its
    /// `calendarItemIdentifier` equals `seriesItemIdentifier` (the series' item ID, which detached
    /// occurrences share even if their event identifier were to differ).
    /// Matching is by start (whole seconds) first; if nothing starts there, an occurrence whose
    /// original `occurrenceDate` is that instant (i.e. the same occurrence, since moved) is accepted.
    /// More than one match at either step is ambiguous; never falls back to another occurrence.
    static func match(_ id: EventOccurrenceID, seriesItemIdentifier: String?, candidates: [OccurrenceCandidate]) -> OccurrenceMatch {
        let inSeries = candidates.indices.filter { i in
            let c = candidates[i]
            if let eid = c.eventIdentifier, eid == id.eventIdentifier { return true }
            if let series = seriesItemIdentifier, let item = c.calendarItemIdentifier, item == series { return true }
            return false
        }
        let byStart = inSeries.filter { EventOccurrenceID.seconds(candidates[$0].start) == id.startSeconds }
        if byStart.count == 1 { return .found(byStart[0]) }
        if byStart.count > 1 { return .ambiguous }
        let byOriginal = inSeries.filter {
            guard let original = candidates[$0].occurrenceDate else { return false }
            return EventOccurrenceID.seconds(original) == id.startSeconds
        }
        if byOriginal.count == 1 { return .found(byOriginal[0]) }
        if byOriginal.count > 1 { return .ambiguous }
        return .notFound
    }

    /// Window queried around the occurrence start. Wide enough that the occurrence overlaps it
    /// whatever its duration (including zero-length events); matching then filters exactly.
    static func searchWindow(around start: Date) -> (start: Date, end: Date) {
        (start.addingTimeInterval(-86_400), start.addingTimeInterval(86_400))
    }
}

enum EventOrdering {
    /// Sort by start, all-day before timed at the same instant, then title (case-insensitive),
    /// then ID; then keep the first `limit`. Returns the kept events and the total count.
    static func sortAndLimit(_ events: [CalendarEvent], limit: Int) -> (events: [CalendarEvent], total: Int) {
        let sorted = events.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            let ta = a.title.lowercased(), tb = b.title.lowercased()
            if ta != tb { return ta < tb }
            return (a.id ?? "") < (b.id ?? "")
        }
        return (Array(sorted.prefix(max(limit, 0))), events.count)
    }
}

/// A calendar chosen by the client.
enum CalendarSelector: Sendable, Equatable {
    case id(String)
    case name(String)
}

enum CalendarNameResolution: Equatable {
    case found(id: String)
    case notFound
    case ambiguous(count: Int)
}

enum CalendarNameResolver {
    /// Exact (case-sensitive) title match wins; otherwise a case-insensitive match. More than one
    /// calendar at the winning level is reported as ambiguous rather than picking one.
    static func resolve(_ name: String, calendars: [(id: String, title: String)]) -> CalendarNameResolution {
        let exact = calendars.filter { $0.title == name }
        if exact.count == 1 { return .found(id: exact[0].id) }
        if exact.count > 1 { return .ambiguous(count: exact.count) }
        let folded = calendars.filter { $0.title.compare(name, options: [.caseInsensitive], locale: nil) == .orderedSame }
        if folded.count == 1 { return .found(id: folded[0].id) }
        if folded.count > 1 { return .ambiguous(count: folded.count) }
        return .notFound
    }
}
