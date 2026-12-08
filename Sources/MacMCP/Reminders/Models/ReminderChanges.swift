import Foundation

/// A due date ready to be written to `EKReminder.dueDateComponents`.
struct ReminderDueSpec: Sendable, Equatable {
    /// Gregorian components. All-day: year/month/day only, no time zone (floating).
    /// Timed: year…minute in the user's time zone, with that time zone set.
    var components: DateComponents
    /// The instant: local start of day for all-day values, otherwise the due time.
    var instant: Date
    var isAllDay: Bool
}

/// Requested change to the due date.
enum ReminderDueChange: Sendable, Equatable {
    case unchanged
    case clear
    case set(ReminderDueSpec)
}

/// Requested change to the time-based alert ("remind date").
enum ReminderRemindChange: Sendable, Equatable {
    case unchanged
    case clear
    case set(Date)
}

/// A generic optional-field change for update.
enum ReminderFieldChange<Value: Sendable & Equatable>: Sendable, Equatable {
    case unchanged
    case clear
    case set(Value)
}

/// Validated input for creating a reminder.
struct ReminderDraft: Sendable, Equatable {
    var title: String
    /// nil = the default list for new reminders.
    var listID: String?
    var due: ReminderDueSpec?
    var remindDate: Date?
    var priority: Int
    var notes: String?
    var url: URL?
}

/// Validated input for updating a reminder. Only fields that are not `.unchanged`/nil are touched.
struct ReminderChanges: Sendable, Equatable {
    var title: String?
    var notes: ReminderFieldChange<String> = .unchanged
    var due: ReminderDueChange = .unchanged
    var remind: ReminderRemindChange = .unchanged
    var priority: Int?
    /// Destination list for a move (already checked to exist and be writable by the module).
    var destinationListID: String?
    var url: ReminderFieldChange<URL> = .unchanged

    var isEmpty: Bool {
        title == nil && notes == .unchanged && due == .unchanged && remind == .unchanged
            && priority == nil && destinationListID == nil && url == .unchanged
    }
}

/// What an update did, for the tool result.
struct ReminderUpdateOutcome: Sendable, Equatable {
    var reminder: Reminder
    /// Names of the fields that changed (schema names, safe for the audit log).
    var updatedFields: [String]
    /// Server-written explanations of automatic alert adjustments.
    var alarmNotes: [String]
}
