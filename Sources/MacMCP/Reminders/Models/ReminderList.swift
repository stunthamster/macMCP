/// A reminder list (an `EKCalendar` of type reminder), decoupled from EventKit.
struct ReminderList: Sendable, Equatable {
    var id: String
    var title: String
    /// Account name (e.g. "iCloud"); helps tell apart lists with the same title.
    var sourceTitle: String
    /// `allowsContentModifications == false`: reminders cannot be added, changed or deleted.
    var isReadOnly: Bool
    /// A subscribed (published, read-only) list.
    var isSubscribed: Bool

    init(id: String, title: String, sourceTitle: String = "", isReadOnly: Bool = false, isSubscribed: Bool = false) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.isReadOnly = isReadOnly
        self.isSubscribed = isSubscribed
    }
}

/// A list together with reminder counts.
struct ReminderListSummary: Sendable, Equatable {
    var list: ReminderList
    var incompleteCount: Int
    /// nil when completed reminders were not counted.
    var completedCount: Int?
}
