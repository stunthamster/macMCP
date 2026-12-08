import Foundation

/// Calendar-specific errors. `CalendarModule.handle` turns these into error results itself, so
/// they need no support in the shared host. Descriptions never echo raw third-party text: names
/// go through `UntrustedContent.inline`.
enum CalendarError: Error, CustomStringConvertible, Equatable {
    /// An argument was present but unusable; `reason` is server-written.
    case invalidArgument(parameter: String, reason: String)
    /// A parameter that this tool does not accept.
    case unknownParameter(name: String, allowed: [String])
    case invalidEventID(parameter: String)
    /// The event (series) no longer exists.
    case eventNotFound
    /// The series exists but no occurrence starts at the time encoded in the ID.
    case occurrenceNotFound(start: String)
    case ambiguousOccurrence(start: String)
    case calendarNotFound(name: String)
    case ambiguousCalendarName(name: String, count: Int)
    case readOnlyCalendar(name: String)
    case noDefaultCalendar
    case nothingToUpdate

    var description: String {
        switch self {
        case .invalidArgument(let parameter, let reason):
            return "Validation error: '\(parameter)' \(reason)"
        case .unknownParameter(let name, let allowed):
            return "Validation error: unknown parameter '\(UntrustedContent.inline(name, maxLength: 60))'. Allowed parameters: \(allowed.sorted().joined(separator: ", "))"
        case .invalidEventID(let parameter):
            return "Validation error: '\(parameter)' is not a valid event ID. Use an ID exactly as returned by calendar_get_events, calendar_search_events, calendar_create_event or calendar_update_event (they look like 'ev1.….…'); IDs from older server versions must be looked up again."
        case .eventNotFound:
            return "Error: event not found. It may have been deleted or moved to another calendar; list or search events again to get a current ID."
        case .occurrenceNotFound(let start):
            return "Error: the recurring event still exists, but it has no occurrence starting at \(start) any more (that occurrence may have been moved, changed or deleted). Nothing was changed. List or search events again to get a current ID."
        case .ambiguousOccurrence(let start):
            return "Error: more than one occurrence of this recurring event starts at \(start), so the ID cannot identify a single occurrence. Nothing was changed."
        case .calendarNotFound(let name):
            return "Error: no calendar named '\(UntrustedContent.inline(name, maxLength: 100))'. Use calendar_list_calendars to see the available calendars."
        case .ambiguousCalendarName(let name, let count):
            return "Error: \(count) calendars are named '\(UntrustedContent.inline(name, maxLength: 100))'. Use calendar_id (from calendar_list_calendars) to pick one."
        case .readOnlyCalendar(let name):
            return "Error: cannot modify calendar '\(UntrustedContent.inline(name, maxLength: 100))' — it is read-only or subscribed."
        case .noDefaultCalendar:
            return "Error: there is no default calendar for new events. Pass calendar_id or calendar_name."
        case .nothingToUpdate:
            return "Validation error: no fields to update were given."
        }
    }
}
