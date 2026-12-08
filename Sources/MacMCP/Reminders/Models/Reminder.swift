import Foundation

/// A reminder's due date as stored by EventKit.
///
/// EventKit stores `dueDateComponents`. Components without an hour are an all-day (date-only)
/// due date; with an hour they are a due time, in `components.timeZone` or floating (local) when
/// that is nil.
enum ReminderDue: Sendable, Equatable {
    /// All-day: a calendar day with no time of day.
    case allDay(year: Int, month: Int, day: Int)
    /// A due time (absolute instant).
    case timed(Date)

    var isAllDay: Bool {
        if case .allDay = self { return true }
        return false
    }
}

/// A non-repeating description of one alarm on a reminder.
struct ReminderAlarmInfo: Sendable, Equatable {
    /// Absolute trigger time, if the alarm is time-based with an absolute date.
    var absoluteDate: Date?
    /// Offset from the due date, for relative alarms (absoluteDate == nil and not location-based).
    var relativeOffset: TimeInterval
    /// True for arrive/leave location alarms.
    var isLocationBased: Bool

    init(absoluteDate: Date? = nil, relativeOffset: TimeInterval = 0, isLocationBased: Bool = false) {
        self.absoluteDate = absoluteDate
        self.relativeOffset = relativeOffset
        self.isLocationBased = isLocationBased
    }
}

/// A reminder snapshot, decoupled from EventKit so filtering, sorting and formatting are testable.
struct Reminder: Sendable, Equatable {
    var id: String
    var title: String
    var listID: String
    var listTitle: String
    /// The containing list does not allow modifications (read-only shared or subscribed list).
    var listIsReadOnly: Bool
    var isCompleted: Bool
    var completionDate: Date?
    var due: ReminderDue?
    /// EventKit priority 0…9 (0 none, 1–4 high, 5 medium, 6–9 low).
    var priority: Int
    /// Kept for in-memory search only; list output never prints it (use reminders_get_reminder).
    var notes: String?
    var isRecurring: Bool
    var creationDate: Date?

    init(
        id: String,
        title: String,
        listID: String = "",
        listTitle: String = "",
        listIsReadOnly: Bool = false,
        isCompleted: Bool = false,
        completionDate: Date? = nil,
        due: ReminderDue? = nil,
        priority: Int = 0,
        notes: String? = nil,
        isRecurring: Bool = false,
        creationDate: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.listID = listID
        self.listTitle = listTitle
        self.listIsReadOnly = listIsReadOnly
        self.isCompleted = isCompleted
        self.completionDate = completionDate
        self.due = due
        self.priority = priority
        self.notes = notes
        self.isRecurring = isRecurring
        self.creationDate = creationDate
    }

    var hasNotes: Bool { !(notes?.isEmpty ?? true) }
}

/// Full details of one reminder.
struct ReminderDetail: Sendable, Equatable {
    var reminder: Reminder
    var url: String?
    var alarms: [ReminderAlarmInfo]
    var lastModifiedDate: Date?

    init(reminder: Reminder, url: String? = nil, alarms: [ReminderAlarmInfo] = [], lastModifiedDate: Date? = nil) {
        self.reminder = reminder
        self.url = url
        self.alarms = alarms
        self.lastModifiedDate = lastModifiedDate
    }
}
