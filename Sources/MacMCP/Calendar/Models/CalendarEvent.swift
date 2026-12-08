import Foundation

/// Why an event's text should be treated as written by someone other than the user.
struct ThirdPartySource: OptionSet, Sendable, Hashable {
    let rawValue: Int
    /// The event has an organizer who is not the current user (an invitation).
    static let invitation = ThirdPartySource(rawValue: 1 << 0)
    /// The event lives in a calendar the user cannot modify.
    static let readOnlyCalendar = ThirdPartySource(rawValue: 1 << 1)
    /// The event comes from a subscribed (internet) calendar.
    static let subscribedCalendar = ThirdPartySource(rawValue: 1 << 2)

    /// Short server-written explanation, e.g. "invitation from another organizer".
    var explanation: String? {
        var reasons: [String] = []
        if contains(.invitation) { reasons.append("invitation from another organizer") }
        if contains(.subscribedCalendar) { reasons.append("subscribed calendar") }
        else if contains(.readOnlyCalendar) { reasons.append("read-only calendar") }
        return reasons.isEmpty ? nil : reasons.joined(separator: ", ")
    }
}

/// Summary of one event occurrence, as listed by get/search. Text fields are raw EventKit values;
/// `CalendarFormatter` sanitizes them on output.
struct CalendarEvent: Sendable, Equatable {
    /// Encoded `EventOccurrenceID`, or nil if EventKit gave no identifier.
    let id: String?
    let title: String
    let calendarID: String
    let calendarTitle: String
    let start: Date
    /// EventKit end. For all-day events this is usually 23:59:59 on the last day.
    let end: Date
    let isAllDay: Bool
    let location: String?
    let availability: String
    let isRecurring: Bool
    /// A recurring occurrence that was modified separately from its series.
    let isDetached: Bool
    let hasNotes: Bool
    let hasAttendees: Bool
    let hasAlerts: Bool
    let organizerName: String?
    let thirdParty: ThirdPartySource

    init(
        id: String?, title: String, calendarID: String = "", calendarTitle: String,
        start: Date, end: Date, isAllDay: Bool, location: String? = nil, availability: String = "busy",
        isRecurring: Bool = false, isDetached: Bool = false, hasNotes: Bool = false,
        hasAttendees: Bool = false, hasAlerts: Bool = false, organizerName: String? = nil,
        thirdParty: ThirdPartySource = []
    ) {
        self.id = id
        self.title = title
        self.calendarID = calendarID
        self.calendarTitle = calendarTitle
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.location = location
        self.availability = availability
        self.isRecurring = isRecurring
        self.isDetached = isDetached
        self.hasNotes = hasNotes
        self.hasAttendees = hasAttendees
        self.hasAlerts = hasAlerts
        self.organizerName = organizerName
        self.thirdParty = thirdParty
    }
}

struct CalendarEventDetail: Sendable {
    let summary: CalendarEvent
    let notes: String?
    let url: String?
    /// Human-readable recurrence, e.g. "Weekly on Mon, Wed, 10 times".
    let recurrenceDescription: String?
    /// The date this occurrence originally had in its series (differs from start when moved).
    let occurrenceDate: Date?
    let attendees: [EventAttendee]
    let alerts: [EventAlert]
    let isReadOnlyCalendar: Bool
    let creationDate: Date?
    let lastModifiedDate: Date?
    let organizer: EventAttendee?
    let organizerIsCurrentUser: Bool
    let timeZone: String?
}

struct EventAttendee: Sendable, Equatable {
    let name: String?
    let email: String?
    let status: String
    let isOrganizer: Bool
}

struct EventAlert: Sendable, Equatable {
    let description: String
}

/// Result of an update, for the response text.
struct UpdateOutcome: Sendable {
    /// The event after saving (its ID may differ from the one supplied).
    let event: CalendarEvent
    let updatedFields: [String]
    let span: EventSpan
    let wasRecurring: Bool
    /// Start and all-day flag of the targeted occurrence *before* the change.
    let originalStart: Date
    let originalIsAllDay: Bool
    let wasFirstOccurrence: Bool
}

/// Result of a delete, for the response text.
struct DeleteOutcome: Sendable {
    let title: String
    let calendarTitle: String
    let span: EventSpan
    let wasRecurring: Bool
    let start: Date
    let end: Date
    let isAllDay: Bool
    let wasFirstOccurrence: Bool
}
