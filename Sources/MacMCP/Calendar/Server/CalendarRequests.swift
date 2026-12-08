import Foundation
import MCP

/// Strict accessor over a tool's arguments: unknown keys are rejected (matching the schemas'
/// `additionalProperties: false`), JSON null counts as absent, and a present value of the wrong
/// type is an error instead of being silently ignored.
struct CalendarArguments {
    let values: [String: Value]

    init(_ arguments: [String: Value]?, tool: String) throws {
        let values = arguments ?? [:]
        let allowed = CalendarToolRegistry.parameterNames[tool] ?? []
        for key in values.keys.sorted() where !allowed.contains(key) {
            throw CalendarError.unknownParameter(name: key, allowed: Array(allowed))
        }
        self.values = values.filter { $0.value != .null }
    }

    func has(_ key: String) -> Bool { values[key] != nil }

    func string(_ key: String) throws -> String? {
        guard let v = values[key] else { return nil }
        guard let s = v.stringValue else {
            throw CalendarError.invalidArgument(parameter: key, reason: "must be a string.")
        }
        return s
    }

    func requiredString(_ key: String) throws -> String {
        guard let s = try string(key) else { throw InputValidation.ValidationError.missing(parameter: key) }
        return s
    }

    func int(_ key: String) throws -> Int? {
        guard let v = values[key] else { return nil }
        guard let i = v.intValue else {
            throw CalendarError.invalidArgument(parameter: key, reason: "must be an integer.")
        }
        return i
    }

    func bool(_ key: String) throws -> Bool? {
        guard let v = values[key] else { return nil }
        guard let b = v.boolValue else {
            throw CalendarError.invalidArgument(parameter: key, reason: "must be true or false.")
        }
        return b
    }

    func object(_ key: String) throws -> [String: Value]? {
        guard let v = values[key] else { return nil }
        guard case .object(let o) = v else {
            throw CalendarError.invalidArgument(parameter: key, reason: "must be an object.")
        }
        return o
    }

    func date(_ key: String, timeZone: TimeZone) throws -> ParsedDate? {
        guard let s = try string(key) else { return nil }
        return try InputValidation.parseDate(s, parameter: key, timeZone: timeZone)
    }

    func requiredDate(_ key: String, timeZone: TimeZone) throws -> ParsedDate {
        guard let d = try date(key, timeZone: timeZone) else { throw InputValidation.ValidationError.missing(parameter: key) }
        return d
    }

    /// `calendar_id` xor `calendar_name`.
    func calendarSelector() throws -> CalendarSelector? {
        let id = try string("calendar_id")
        let name = try string("calendar_name")
        if id != nil, name != nil {
            throw CalendarError.invalidArgument(parameter: "calendar_name", reason: "cannot be combined with calendar_id; give one of them.")
        }
        if let id {
            try InputValidation.validateCalendarID(id, parameter: "calendar_id")
            return .id(id)
        }
        if let name {
            try InputValidation.validateString(name, parameter: "calendar_name", maxLength: 200)
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw InputValidation.ValidationError.empty(parameter: "calendar_name")
            }
            return .name(name)
        }
        return nil
    }
}

enum EventAvailability: String, CaseIterable, Sendable {
    case busy, free, tentative, unavailable

    static func parse(_ value: String) throws -> EventAvailability {
        guard let a = EventAvailability(rawValue: value) else {
            throw InputValidation.ValidationError.invalidValue(parameter: "availability", allowed: allCases.map(\.rawValue))
        }
        return a
    }
}

/// A field that an update either sets or clears.
enum FieldChange<T: Sendable & Equatable>: Sendable, Equatable {
    case set(T)
    case clear
}

enum AlertLimits {
    /// 0 … 28 days before the start.
    static let minutesRange = 0...40_320

    static func validate(_ minutes: Int, allowRemove: Bool) throws -> FieldChange<Int> {
        if allowRemove, minutes == -1 { return .clear }
        guard minutesRange.contains(minutes) else {
            let removal = allowRemove ? ", or -1 to remove all alerts" : ""
            throw CalendarError.invalidArgument(parameter: "alert_minutes", reason: "must be from \(minutesRange.lowerBound) to \(minutesRange.upperBound) minutes before the start (28 days)\(removal).")
        }
        return .set(minutes)
    }
}

// MARK: - Requests

struct EventQueryRequest: Sendable, Equatable {
    static let defaultLimit = 50
    static let limitRange = 1...200

    let start: Date
    let end: Date
    let calendar: CalendarSelector?
    let limit: Int
    /// Search text (search only).
    let query: String?

    static func parse(_ arguments: [String: Value]?, tool: String, timeZone: TimeZone = .current) throws -> EventQueryRequest {
        let args = try CalendarArguments(arguments, tool: tool)
        var query: String? = nil
        if tool == "calendar_search_events" {
            let q = try args.requiredString("query")
            try InputValidation.validateString(q, parameter: "query", maxLength: 200)
            guard !q.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw InputValidation.ValidationError.empty(parameter: "query")
            }
            query = q
        }
        let start = try args.requiredDate("start_date", timeZone: timeZone)
        let end = try args.requiredDate("end_date", timeZone: timeZone)
        let range = try EventTimingLogic.queryRange(start: start, end: end, calendar: EventTimingLogic.gregorian(timeZone))
        var limit = defaultLimit
        if let l = try args.int("limit") {
            guard limitRange.contains(l) else {
                throw CalendarError.invalidArgument(parameter: "limit", reason: "must be from \(limitRange.lowerBound) to \(limitRange.upperBound).")
            }
            limit = l
        }
        return EventQueryRequest(start: range.start, end: range.end, calendar: try args.calendarSelector(), limit: limit, query: query)
    }
}

struct CreateEventRequest: Sendable, Equatable {
    let title: String
    let timing: EventTiming
    let calendar: CalendarSelector?
    let location: String?
    let notes: String?
    let url: URL?
    let alertMinutes: Int?
    let availability: EventAvailability
    let recurrence: RecurrenceSpec?

    static func parse(_ arguments: [String: Value]?, timeZone: TimeZone = .current) throws -> CreateEventRequest {
        let args = try CalendarArguments(arguments, tool: "calendar_create_event")
        let title = try args.requiredString("title")
        try InputValidation.validateEventTitle(title)

        let calendar = EventTimingLogic.gregorian(timeZone)
        let timing = try EventTimingLogic.forCreate(
            start: try args.requiredDate("start_date", timeZone: timeZone),
            end: try args.date("end_date", timeZone: timeZone),
            isAllDay: try args.bool("is_all_day"),
            calendar: calendar
        )

        var location: String? = nil
        if let l = try args.string("location") {
            try InputValidation.validateString(l, parameter: "location", maxLength: 500)
            location = l.isEmpty ? nil : l
        }
        var notes: String? = nil
        if let n = try args.string("notes") {
            try InputValidation.validateNotes(n)
            notes = n.isEmpty ? nil : n
        }
        var url: URL? = nil
        if let u = try args.string("url") {
            url = try InputValidation.validateURL(u, parameter: "url")
        }
        var alert: Int? = nil
        if let m = try args.int("alert_minutes"), case .set(let minutes) = try AlertLimits.validate(m, allowRemove: false) {
            alert = minutes
        }
        let availability = try args.string("availability").map(EventAvailability.parse) ?? .busy
        let recurrence = try args.object("recurrence").map {
            try RecurrenceSpec.parse($0, timing: timing, calendar: calendar, timeZone: timeZone)
        }

        return CreateEventRequest(
            title: title, timing: timing, calendar: try args.calendarSelector(),
            location: location, notes: notes, url: url, alertMinutes: alert,
            availability: availability, recurrence: recurrence
        )
    }
}

struct UpdateEventRequest: Sendable, Equatable {
    let id: EventOccurrenceID
    let title: String?
    let start: ParsedDate?
    let end: ParsedDate?
    let isAllDay: Bool?
    let location: FieldChange<String>?
    let notes: FieldChange<String>?
    let url: FieldChange<URL>?
    let alert: FieldChange<Int>?
    let calendar: CalendarSelector?
    let availability: EventAvailability?
    let span: EventSpan

    var changesTiming: Bool { start != nil || end != nil || isAllDay != nil }

    /// Names of the parameters that change something (for the result and the audit log).
    var fieldNames: [String] {
        var names: [String] = []
        if title != nil { names.append("title") }
        if start != nil { names.append("start_date") }
        if end != nil { names.append("end_date") }
        if isAllDay != nil { names.append("is_all_day") }
        if location != nil { names.append("location") }
        if notes != nil { names.append("notes") }
        if url != nil { names.append("url") }
        if alert != nil { names.append("alert_minutes") }
        if calendar != nil { names.append("calendar") }
        if availability != nil { names.append("availability") }
        return names
    }

    static func parse(_ arguments: [String: Value]?, timeZone: TimeZone = .current) throws -> UpdateEventRequest {
        let args = try CalendarArguments(arguments, tool: "calendar_update_event")
        let id = try EventOccurrenceID.decode(try args.requiredString("event_id"))

        var title: String? = nil
        if let t = try args.string("title") {
            try InputValidation.validateEventTitle(t)
            title = t
        }
        var location: FieldChange<String>? = nil
        if let l = try args.string("location") {
            try InputValidation.validateString(l, parameter: "location", maxLength: 500)
            location = l.isEmpty ? .clear : .set(l)
        }
        var notes: FieldChange<String>? = nil
        if let n = try args.string("notes") {
            try InputValidation.validateNotes(n)
            notes = n.isEmpty ? .clear : .set(n)
        }
        var url: FieldChange<URL>? = nil
        if let u = try args.string("url") {
            url = try InputValidation.validateURL(u, parameter: "url").map { .set($0) } ?? .clear
        }
        let alert = try args.int("alert_minutes").map { try AlertLimits.validate($0, allowRemove: true) }

        let request = UpdateEventRequest(
            id: id,
            title: title,
            start: try args.date("start_date", timeZone: timeZone),
            end: try args.date("end_date", timeZone: timeZone),
            isAllDay: try args.bool("is_all_day"),
            location: location,
            notes: notes,
            url: url,
            alert: alert,
            calendar: try args.calendarSelector(),
            availability: try args.string("availability").map(EventAvailability.parse),
            span: try EventSpan.parse(try args.string("update_span"), parameter: "update_span")
        )
        guard !request.fieldNames.isEmpty else { throw CalendarError.nothingToUpdate }
        return request
    }
}

struct DeleteEventRequest: Sendable, Equatable {
    let id: EventOccurrenceID
    let span: EventSpan

    static func parse(_ arguments: [String: Value]?) throws -> DeleteEventRequest {
        let args = try CalendarArguments(arguments, tool: "calendar_delete_event")
        return DeleteEventRequest(
            id: try EventOccurrenceID.decode(try args.requiredString("event_id")),
            span: try EventSpan.parse(try args.string("delete_span"), parameter: "delete_span")
        )
    }
}

struct GetEventRequest: Sendable, Equatable {
    let id: EventOccurrenceID

    static func parse(_ arguments: [String: Value]?) throws -> GetEventRequest {
        let args = try CalendarArguments(arguments, tool: "calendar_get_event")
        return GetEventRequest(id: try EventOccurrenceID.decode(try args.requiredString("event_id")))
    }
}
