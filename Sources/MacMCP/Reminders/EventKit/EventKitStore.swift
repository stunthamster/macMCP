@preconcurrency import EventKit
import Foundation

/// EventKit-backed Reminders store. Converts `EKReminder`/`EKCalendar` to plain snapshots at
/// once; all decision logic (dates, alarms, filtering, guards) lives in pure helpers so it can
/// be tested without an `EKEventStore`.
///
/// NOTE: nothing in this file is exercised by the automated tests — it needs the real store.
actor EventKitStore: RemindersBackend {
    private let store = EKEventStore()

    // MARK: - Authorization

    func requestAccess() async throws {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        switch status {
        case .fullAccess:
            return
        case .restricted:
            throw EventKitError.accessRestricted
        case .denied:
            throw EventKitError.permissionDenied
        case .notDetermined, .writeOnly:
            fallthrough
        @unknown default:
            let granted = try await store.requestFullAccessToReminders()
            if !granted {
                throw EventKitError.permissionDenied
            }
        }
    }

    // MARK: - Lists

    func fetchLists() -> [ReminderList] {
        store.calendars(for: .reminder).map(mapList)
    }

    func defaultListID() -> String? {
        store.defaultCalendarForNewReminders()?.calendarIdentifier
    }

    func createList(name: String) throws -> ReminderList {
        let calendar = EKCalendar(for: .reminder, eventStore: store)
        calendar.title = name
        guard let source = reminderSourceForNewList() else {
            throw EventKitError.saveFailed(underlying: NSError(domain: "macMCP", code: 1, userInfo: [NSLocalizedDescriptionKey: "No account that supports reminder lists is available"]))
        }
        calendar.source = source
        do {
            try store.saveCalendar(calendar, commit: true)
        } catch {
            throw EventKitError.saveFailed(underlying: error)
        }
        return mapList(calendar)
    }

    func deleteList(id: String, expectedReminderCount: Int) async throws -> ReminderList {
        let calendar = try reminderCalendar(id: id)
        guard calendar.allowsContentModifications else {
            throw EventKitError.readOnlyList(listName: calendar.title)
        }
        // Re-count right before removing, so a list that changed since the guard ran is kept.
        let reminders = try await fetchRaw(store.predicateForReminders(in: [calendar]))
        guard reminders.count == expectedReminderCount else {
            throw RemindersToolError("Nothing was deleted: the list's reminder count changed to \(reminders.count) while deleting. Check the list again with the user.")
        }
        let snapshot = mapList(calendar)
        do {
            try store.removeCalendar(calendar, commit: true)
        } catch {
            throw EventKitError.deleteFailed(underlying: error)
        }
        return snapshot
    }

    // MARK: - Reading reminders

    func fetchIncompleteReminders(listID: String?) async throws -> [Reminder] {
        let calendars = try listID.map { [try reminderCalendar(id: $0)] }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
        return try await fetchRaw(predicate).map(mapReminder)
    }

    func fetchCompletedReminders(listID: String?) async throws -> [Reminder] {
        let calendars = try listID.map { [try reminderCalendar(id: $0)] }
        let predicate = store.predicateForCompletedReminders(withCompletionDateStarting: nil, ending: nil, calendars: calendars)
        return try await fetchRaw(predicate).map(mapReminder)
    }

    func fetchAllReminders(listID: String?) async throws -> [Reminder] {
        let calendars = try listID.map { [try reminderCalendar(id: $0)] }
        return try await fetchRaw(store.predicateForReminders(in: calendars)).map(mapReminder)
    }

    func fetchReminderDetail(id: String) throws -> ReminderDetail {
        mapDetail(try reminder(id: id))
    }

    // MARK: - Writing reminders

    func createReminder(_ draft: ReminderDraft) throws -> ReminderDetail {
        let calendar: EKCalendar
        if let listID = draft.listID {
            calendar = try reminderCalendar(id: listID)
        } else if let defaultCalendar = store.defaultCalendarForNewReminders() {
            calendar = defaultCalendar
        } else {
            throw RemindersToolError("There is no default reminder list. Pass list_id or list_name.")
        }
        guard calendar.allowsContentModifications else {
            throw EventKitError.readOnlyList(listName: calendar.title)
        }

        let reminder = EKReminder(eventStore: store)
        reminder.calendar = calendar
        reminder.title = draft.title
        reminder.dueDateComponents = draft.due?.components
        if let alarmDate = ReminderAlarmPlanner.alarmForCreate(due: draft.due, remindDate: draft.remindDate) {
            reminder.addAlarm(EKAlarm(absoluteDate: alarmDate))
        }
        reminder.priority = draft.priority
        reminder.notes = draft.notes
        reminder.url = draft.url

        do {
            try store.save(reminder, commit: true)
        } catch {
            throw EventKitError.saveFailed(underlying: error)
        }
        return mapDetail(reminder)
    }

    func setCompleted(id: String, completed: Bool) throws -> Reminder {
        let reminder = try reminder(id: id)
        try requireWritable(reminder)
        // Setting isCompleted also sets (true) or clears (false) completionDate.
        reminder.isCompleted = completed
        try save(reminder)
        return mapReminder(reminder)
    }

    func deleteReminder(id: String) throws -> Reminder {
        let reminder = try reminder(id: id)
        try requireWritable(reminder)
        let snapshot = mapReminder(reminder)
        do {
            try store.remove(reminder, commit: true)
        } catch {
            throw EventKitError.deleteFailed(underlying: error)
        }
        return snapshot
    }

    func updateReminder(id: String, changes: ReminderChanges) throws -> ReminderUpdateOutcome {
        let reminder = try reminder(id: id)
        try requireWritable(reminder)

        // Resolve and check everything that can fail before mutating anything.
        var destination: EKCalendar?
        if let listID = changes.destinationListID {
            let calendar = try reminderCalendar(id: listID)
            guard calendar.allowsContentModifications else {
                throw EventKitError.readOnlyList(listName: calendar.title)
            }
            destination = calendar
        }
        let existingAlarms = reminder.alarms ?? []
        var oldTimedDue: Date?
        if case .timed(let date) = ReminderDates.due(from: reminder.dueDateComponents) {
            oldTimedDue = date
        }
        let plan = ReminderAlarmPlanner.planForUpdate(
            oldTimedDue: oldTimedDue,
            alarms: existingAlarms.map(alarmInfo),
            due: changes.due,
            remind: changes.remind
        )

        var updated: [String] = []
        if let title = changes.title {
            reminder.title = title
            updated.append("title")
        }
        switch changes.notes {
        case .unchanged: break
        case .clear: reminder.notes = nil; updated.append("notes")
        case .set(let notes): reminder.notes = notes; updated.append("notes")
        }
        switch changes.due {
        case .unchanged: break
        case .clear: reminder.dueDateComponents = nil; updated.append("due_date")
        case .set(let spec): reminder.dueDateComponents = spec.components; updated.append("due_date")
        }
        if plan.changesAlarms {
            for (alarm, action) in zip(existingAlarms, plan.actions) {
                switch action {
                case .keep:
                    break
                case .remove:
                    reminder.removeAlarm(alarm)
                case .moveTo(let date):
                    reminder.removeAlarm(alarm)
                    reminder.addAlarm(EKAlarm(absoluteDate: date))
                }
            }
            if let add = plan.add {
                reminder.addAlarm(EKAlarm(absoluteDate: add))
            }
        }
        if changes.remind != .unchanged || plan.changesAlarms {
            updated.append("remind_date")
        }
        if let priority = changes.priority {
            reminder.priority = priority
            updated.append("priority")
        }
        if let destination {
            reminder.calendar = destination
            updated.append("list")
        }
        switch changes.url {
        case .unchanged: break
        case .clear: reminder.url = nil; updated.append("url")
        case .set(let url): reminder.url = url; updated.append("url")
        }

        try save(reminder)
        return ReminderUpdateOutcome(reminder: mapReminder(reminder), updatedFields: updated, alarmNotes: plan.notes)
    }

    // MARK: - Helpers

    /// Look up a reminder list; refuses ids of event calendars (so a Calendar id can never be
    /// used to delete or write into an event calendar through these tools).
    private func reminderCalendar(id: String) throws -> EKCalendar {
        guard let calendar = store.calendar(withIdentifier: id),
              calendar.allowedEntityTypes.contains(.reminder) else {
            throw EventKitError.calendarNotFound(id: id)
        }
        return calendar
    }

    private func reminder(id: String) throws -> EKReminder {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw EventKitError.reminderNotFound(id: id)
        }
        return reminder
    }

    private func requireWritable(_ reminder: EKReminder) throws {
        if let calendar = reminder.calendar, !calendar.allowsContentModifications {
            throw EventKitError.readOnlyList(listName: calendar.title)
        }
    }

    /// Save, discarding the in-memory changes on failure so a later save of the same (cached)
    /// object cannot commit them by accident.
    private func save(_ reminder: EKReminder) throws {
        do {
            try store.save(reminder, commit: true)
        } catch {
            reminder.rollback()
            throw EventKitError.saveFailed(underlying: error)
        }
    }

    /// The account for a new list: the default reminders list's account, else any account that
    /// already holds reminder lists, else the local account.
    private func reminderSourceForNewList() -> EKSource? {
        if let source = store.defaultCalendarForNewReminders()?.source {
            return source
        }
        if let source = store.sources.first(where: { !$0.calendars(for: .reminder).isEmpty }) {
            return source
        }
        return store.sources.first(where: { $0.sourceType == .local })
    }

    /// Wrapper to pass non-Sendable EKReminder arrays out of the fetch callback.
    /// Safe because the objects are only touched inside this actor afterwards.
    private struct UncheckedReminders: @unchecked Sendable {
        let value: [EKReminder]
    }

    private func fetchRaw(_ predicate: NSPredicate) async throws -> [EKReminder] {
        let wrapped: UncheckedReminders = try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                if let reminders {
                    continuation.resume(returning: UncheckedReminders(value: reminders))
                } else {
                    continuation.resume(throwing: EventKitError.fetchFailed(
                        underlying: NSError(domain: "macMCP", code: 2, userInfo: [NSLocalizedDescriptionKey: "Fetch returned nil"])
                    ))
                }
            }
        }
        return wrapped.value
    }

    private func mapList(_ calendar: EKCalendar) -> ReminderList {
        ReminderList(
            id: calendar.calendarIdentifier,
            title: calendar.title,
            sourceTitle: calendar.source?.title ?? "",
            isReadOnly: !calendar.allowsContentModifications,
            isSubscribed: calendar.isSubscribed
        )
    }

    private func mapReminder(_ r: EKReminder) -> Reminder {
        Reminder(
            id: r.calendarItemIdentifier,
            title: r.title ?? "",
            listID: r.calendar?.calendarIdentifier ?? "",
            listTitle: r.calendar?.title ?? "",
            listIsReadOnly: r.calendar.map { !$0.allowsContentModifications } ?? false,
            isCompleted: r.isCompleted,
            completionDate: r.completionDate,
            due: ReminderDates.due(from: r.dueDateComponents),
            priority: r.priority,
            notes: r.notes,
            isRecurring: r.hasRecurrenceRules,
            creationDate: r.creationDate
        )
    }

    private func mapDetail(_ r: EKReminder) -> ReminderDetail {
        ReminderDetail(
            reminder: mapReminder(r),
            url: r.url?.absoluteString,
            alarms: (r.alarms ?? []).map(alarmInfo),
            lastModifiedDate: r.lastModifiedDate
        )
    }

    private func alarmInfo(_ alarm: EKAlarm) -> ReminderAlarmInfo {
        ReminderAlarmInfo(
            absoluteDate: alarm.absoluteDate,
            relativeOffset: alarm.relativeOffset,
            isLocationBased: alarm.structuredLocation != nil || alarm.proximity != .none
        )
    }
}
