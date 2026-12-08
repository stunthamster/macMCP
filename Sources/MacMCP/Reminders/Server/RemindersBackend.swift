import Foundation

/// The Reminders data store as seen by `RemindersModule`. `EventKitStore` is the real
/// implementation; tests use an in-memory fake so module logic runs without EventKit.
///
/// All values crossing this boundary are plain `Sendable` snapshots.
protocol RemindersBackend: Sendable {
    /// Ensure full access to reminders (may show the system permission dialog once).
    func requestAccess() async throws

    func fetchLists() async throws -> [ReminderList]
    /// Id of the list new reminders go to by default, if any.
    func defaultListID() async throws -> String?

    /// Incomplete reminders, optionally in one list.
    func fetchIncompleteReminders(listID: String?) async throws -> [Reminder]
    /// Completed reminders (all history), optionally in one list.
    func fetchCompletedReminders(listID: String?) async throws -> [Reminder]
    /// All reminders, optionally in one list.
    func fetchAllReminders(listID: String?) async throws -> [Reminder]

    func fetchReminderDetail(id: String) async throws -> ReminderDetail
    func createReminder(_ draft: ReminderDraft) async throws -> ReminderDetail
    func setCompleted(id: String, completed: Bool) async throws -> Reminder
    func deleteReminder(id: String) async throws -> Reminder
    func updateReminder(id: String, changes: ReminderChanges) async throws -> ReminderUpdateOutcome

    func createList(name: String) async throws -> ReminderList
    /// Delete a list after re-counting its reminders; throws if the count is not
    /// `expectedReminderCount` (the list changed since the caller checked).
    func deleteList(id: String, expectedReminderCount: Int) async throws -> ReminderList
}
