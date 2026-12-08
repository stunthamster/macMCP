import Foundation
import MCP

/// Reminders tools (EventKit). Access is requested lazily on the first call to one of these
/// tools, never before the MCP handshake, and only after the arguments passed basic checks.
final class RemindersModule: ToolModule {
    let name = "reminders"
    let tools: [Tool]
    private let allowedArguments: [String: Set<String>]
    private let backend: any RemindersBackend
    private let rateLimiter: RateLimiter
    private let access: LazyAccessGate
    /// nil = the system time zone at the time of each call.
    private let fixedTimeZone: TimeZone?

    init(
        backend: any RemindersBackend = EventKitStore(),
        rateLimiter: RateLimiter = RateLimiter(),
        timeZone: TimeZone? = nil
    ) {
        self.backend = backend
        self.rateLimiter = rateLimiter
        self.fixedTimeZone = timeZone
        self.tools = RemindersToolRegistry.allTools()
        self.allowedArguments = RemindersToolRegistry.allowedArguments(tools)
        self.access = LazyAccessGate { try await backend.requestAccess() }
    }

    private var timeZone: TimeZone { fixedTimeZone ?? .current }

    func handle(name: String, arguments: [String: Value]?) async throws -> CallTool.Result? {
        guard let allowed = allowedArguments[name] else { return nil }
        do {
            let args = try ReminderArguments(arguments, allowed: allowed)
            try await access.ensure()
            switch name {
            case "reminders_list_lists": return try await handleListLists(args)
            case "reminders_get_reminders": return try await handleGetReminders(args)
            case "reminders_get_reminder": return try await handleGetReminder(args)
            case "reminders_create_reminder": return try await handleCreateReminder(args)
            case "reminders_complete_reminder": return try await handleCompleteReminder(args)
            case "reminders_delete_reminder": return try await handleDeleteReminder(args)
            case "reminders_update_reminder": return try await handleUpdateReminder(args)
            case "reminders_create_list": return try await handleCreateList(args)
            case "reminders_delete_list": return try await handleDeleteList(args)
            case "reminders_search": return try await handleSearch(args)
            default: return nil
            }
        } catch let error as RemindersToolError {
            return ToolResult.error("Error: \(error.description)")
        }
    }

    // MARK: - Read tools

    private func handleListLists(_ args: ReminderArguments) async throws -> CallTool.Result {
        let includeCompleted = try args.bool("include_completed_count") ?? false
        let lists = try await backend.fetchLists()
        let incomplete = ReminderQuery.countsByList(try await backend.fetchIncompleteReminders(listID: nil))
        let completed = includeCompleted
            ? ReminderQuery.countsByList(try await backend.fetchCompletedReminders(listID: nil))
            : nil
        let summaries = ReminderQuery.sortedLists(lists).map { list in
            ReminderListSummary(
                list: list,
                incompleteCount: incomplete[list.id] ?? 0,
                completedCount: completed.map { $0[list.id] ?? 0 }
            )
        }
        let defaultID = try await backend.defaultListID()
        return ToolResult.text(ReminderFormatter.formatLists(summaries, defaultListID: defaultID))
    }

    private func handleGetReminders(_ args: ReminderArguments) async throws -> CallTool.Result {
        let includeCompleted = try args.bool("include_completed") ?? false
        let limit = try args.int("limit", in: 1...RemindersToolRegistry.maxLimit, default: RemindersToolRegistry.defaultLimit)
        let after = try args.string("due_after").map { try InputValidation.parseDate($0, parameter: "due_after", timeZone: timeZone) }
        let before = try args.string("due_before").map { try InputValidation.parseDate($0, parameter: "due_before", timeZone: timeZone) }
        guard let range = ReminderDueRange.make(after: after, before: before) else {
            throw RemindersToolError("due_after must not be later than due_before.")
        }
        let list = try await resolveList(args)

        let reminders = includeCompleted
            ? try await backend.fetchAllReminders(listID: list?.id)
            : try await backend.fetchIncompleteReminders(listID: list?.id)
        let filtered = ReminderQuery.filter(reminders, includeCompleted: includeCompleted, dueRange: range, timeZone: timeZone)
        let page = ReminderQuery.page(filtered, limit: limit, timeZone: timeZone)

        var subject = includeCompleted ? "reminders" : "incomplete reminders"
        if let list { subject += " in list \(ReminderFormatter.quoted(list.title, maxLength: 100))" }
        if !range.isUnbounded { subject += " in the requested due-date window" }
        return ToolResult.text(ReminderFormatter.formatPage(
            page, subject: subject, emptyMessage: "No \(subject).", limit: limit, timeZone: timeZone
        ))
    }

    private func handleGetReminder(_ args: ReminderArguments) async throws -> CallTool.Result {
        let id = try reminderID(args)
        let detail = try await backend.fetchReminderDetail(id: id)
        return ToolResult.text(ReminderFormatter.formatDetail(detail, timeZone: timeZone))
    }

    private func handleSearch(_ args: ReminderArguments) async throws -> CallTool.Result {
        let query = try args.requiredString("query")
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw InputValidation.ValidationError.empty(parameter: "query")
        }
        try InputValidation.validateString(query, parameter: "query", maxLength: 500)
        let includeCompleted = try args.bool("include_completed") ?? false
        let limit = try args.int("limit", in: 1...RemindersToolRegistry.maxLimit, default: RemindersToolRegistry.defaultLimit)
        let list = try await resolveList(args)

        let reminders = includeCompleted
            ? try await backend.fetchAllReminders(listID: list?.id)
            : try await backend.fetchIncompleteReminders(listID: list?.id)
        let matched = ReminderQuery.filter(reminders, includeCompleted: includeCompleted, timeZone: timeZone)
            .filter { ReminderQuery.matches($0, query: query) }
        let page = ReminderQuery.page(matched, limit: limit, timeZone: timeZone)

        var subject = (includeCompleted ? "reminders" : "incomplete reminders") + " matching \(ReminderFormatter.quoted(query, maxLength: 100))"
        if let list { subject += " in list \(ReminderFormatter.quoted(list.title, maxLength: 100))" }
        return ToolResult.text(ReminderFormatter.formatPage(
            page, subject: subject, emptyMessage: "No \(subject).", limit: limit, timeZone: timeZone
        ))
    }

    // MARK: - Write tools

    private func handleCreateReminder(_ args: ReminderArguments) async throws -> CallTool.Result {
        let title = try args.requiredString("title")
        try ReminderValidation.title(title)
        let due = try args.string("due_date").map {
            ReminderDates.dueSpec(from: try InputValidation.parseDate($0, parameter: "due_date", timeZone: timeZone), timeZone: timeZone)
        }
        let remindDate = try args.string("remind_date").map { try parseRemindDate($0) }
        let priority = try args.string("priority").map { try ReminderValidation.priority($0) } ?? 0
        var notes: String?
        if let n = try args.string("notes") {
            try InputValidation.validateNotes(n)
            notes = n.isEmpty ? nil : n
        }
        let url = try args.string("url").flatMap { try InputValidation.validateURL($0, parameter: "url", allowMessageLinks: true) }
        let list = try await resolveList(args)
        if let list { try requireWritable(list) }

        try await rateLimiter.checkCreate()
        let detail = try await backend.createReminder(ReminderDraft(
            title: title, listID: list?.id, due: due, remindDate: remindDate,
            priority: priority, notes: notes, url: url
        ))
        await rateLimiter.recordCreate()

        AuditLog.record(
            "reminders_create_reminder",
            ids: ["id": detail.reminder.id, "list": detail.reminder.listID],
            attributes: [
                "has_due_date": .bool(due != nil),
                "all_day": .bool(due?.isAllDay ?? false),
                "alerts": .int(detail.alarms.count),
            ]
        )
        return ToolResult.text(ReminderFormatter.formatCreated(detail, timeZone: timeZone))
    }

    private func handleCompleteReminder(_ args: ReminderArguments) async throws -> CallTool.Result {
        let id = try reminderID(args)
        let completed = try args.bool("completed") ?? true

        try await rateLimiter.checkWrite()
        let reminder = try await backend.setCompleted(id: id, completed: completed)
        await rateLimiter.recordWrite()

        AuditLog.record("reminders_complete_reminder", ids: ["id": id], attributes: ["completed": .bool(completed)])
        let action = completed ? "Marked done" : "Marked not done"
        return ToolResult.text("\(action): \(ReminderFormatter.quoted(reminder.title)) (id: \(reminder.id)).")
    }

    private func handleDeleteReminder(_ args: ReminderArguments) async throws -> CallTool.Result {
        let id = try reminderID(args)

        try await rateLimiter.checkDelete()
        let reminder = try await backend.deleteReminder(id: id)
        await rateLimiter.recordDelete()

        AuditLog.record("reminders_delete_reminder", ids: ["id": id, "list": reminder.listID])
        return ToolResult.text("Deleted reminder \(ReminderFormatter.quoted(reminder.title)) from list \(ReminderFormatter.quoted(reminder.listTitle, maxLength: 100)).")
    }

    private func handleUpdateReminder(_ args: ReminderArguments) async throws -> CallTool.Result {
        let id = try reminderID(args)
        var changes = ReminderChanges()

        if let title = try args.string("title") {
            try ReminderValidation.title(title)
            changes.title = title
        }
        if let notes = try args.string("notes") {
            try InputValidation.validateNotes(notes)
            changes.notes = notes.isEmpty ? .clear : .set(notes)
        }
        if let due = try args.string("due_date") {
            if Self.isClear(due) {
                changes.due = .clear
            } else {
                let parsed = try InputValidation.parseDate(due, parameter: "due_date", timeZone: timeZone)
                changes.due = .set(ReminderDates.dueSpec(from: parsed, timeZone: timeZone))
            }
        }
        if let remind = try args.string("remind_date") {
            changes.remind = Self.isClear(remind) ? .clear : .set(try parseRemindDate(remind))
        }
        if let priority = try args.string("priority") {
            changes.priority = try ReminderValidation.priority(priority)
        }
        if let url = try args.string("url") {
            changes.url = try InputValidation.validateURL(url, parameter: "url", allowMessageLinks: true).map { .set($0) } ?? .clear
        }
        if let list = try await resolveList(args) {
            // Checked up front so nothing is changed when the destination cannot take reminders.
            try requireWritable(list)
            changes.destinationListID = list.id
        }
        guard !changes.isEmpty else {
            throw RemindersToolError("No changes given. Pass at least one field to change besides reminder_id.")
        }

        try await rateLimiter.checkWrite()
        let outcome = try await backend.updateReminder(id: id, changes: changes)
        await rateLimiter.recordWrite()

        AuditLog.record("reminders_update_reminder", ids: ["id": id], fields: outcome.updatedFields)
        return ToolResult.text(ReminderFormatter.formatUpdated(outcome, timeZone: timeZone))
    }

    private func handleCreateList(_ args: ReminderArguments) async throws -> CallTool.Result {
        let name = try args.requiredString("name")
        try ReminderValidation.listName(name, parameter: "name")
        let existing = try await backend.fetchLists()

        try await rateLimiter.checkCreate()
        let list = try await backend.createList(name: name)
        await rateLimiter.recordCreate()

        AuditLog.record("reminders_create_list", ids: ["id": list.id])
        var output = "Created list \(ReminderFormatter.quoted(list.title, maxLength: 200)) (id: \(list.id))."
        if existing.contains(where: { $0.title.compare(name, options: .caseInsensitive) == .orderedSame }) {
            output += " Another list already has this name; use list IDs to tell them apart."
        }
        return ToolResult.text(output)
    }

    private func handleDeleteList(_ args: ReminderArguments) async throws -> CallTool.Result {
        let listID = try args.requiredString("list_id")
        try InputValidation.validateCalendarID(listID, parameter: "list_id")
        let expected = try args.int("expected_reminder_count")
        if let expected, expected < 0 {
            throw RemindersToolError("'expected_reminder_count' must be 0 or more.")
        }

        guard let list = try await backend.fetchLists().first(where: { $0.id == listID }) else {
            throw EventKitError.calendarNotFound(id: listID)
        }
        try requireWritable(list)
        let reminders = try await backend.fetchAllReminders(listID: listID)
        let completed = reminders.filter(\.isCompleted).count
        let incomplete = reminders.count - completed

        switch ReminderListDeletionGuard.evaluate(listTitle: list.title, incomplete: incomplete, completed: completed, expected: expected) {
        case .refuse(let message):
            AuditLog.record("reminders_delete_list", ids: ["id": listID], attributes: ["refused": .bool(true), "reminder_count": .int(reminders.count)])
            throw RemindersToolError(message)
        case .proceed(let weight):
            try await rateLimiter.checkDelete(weight: weight)
            _ = try await backend.deleteList(id: listID, expectedReminderCount: reminders.count)
            await rateLimiter.recordDelete(weight: weight)
        }

        AuditLog.record("reminders_delete_list", ids: ["id": listID], attributes: ["reminder_count": .int(reminders.count)])
        return ToolResult.text("Deleted list \(ReminderFormatter.quoted(list.title, maxLength: 200)) and its \(reminders.count) reminder(s) (\(incomplete) incomplete, \(completed) completed).")
    }

    // MARK: - Helpers

    private func reminderID(_ args: ReminderArguments) throws -> String {
        let id = try args.requiredString("reminder_id")
        try InputValidation.validateCalendarID(id, parameter: "reminder_id")
        return id
    }

    private static func isClear(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        return v.isEmpty || v == "clear"
    }

    /// An alert needs a time of day: a date-only value is rejected rather than firing at midnight.
    private func parseRemindDate(_ value: String) throws -> Date {
        let parsed = try InputValidation.parseDate(value, parameter: "remind_date", timeZone: timeZone)
        guard !parsed.isDateOnly else {
            throw RemindersToolError("'remind_date' needs a time of day, e.g. '2026-03-15T09:00' (local time).")
        }
        return parsed.date
    }

    private func requireWritable(_ list: ReminderList) throws {
        if list.isReadOnly { throw EventKitError.readOnlyList(listName: list.title) }
    }

    /// Resolve `list_id` / `list_name` to a list (nil when neither is given).
    private func resolveList(_ args: ReminderArguments) async throws -> ReminderList? {
        let id = try args.string("list_id")
        let name = try args.string("list_name")
        if id != nil && name != nil {
            throw RemindersToolError("Pass either list_id or list_name, not both.")
        }
        if let id {
            try InputValidation.validateCalendarID(id, parameter: "list_id")
            guard let list = try await backend.fetchLists().first(where: { $0.id == id }) else {
                throw EventKitError.calendarNotFound(id: id)
            }
            return list
        }
        guard let name else { return nil }
        try ReminderValidation.listName(name, parameter: "list_name")
        switch ReminderQuery.resolveList(named: name, in: try await backend.fetchLists()) {
        case .found(let list):
            return list
        case .notFound:
            throw RemindersToolError("No reminder list is named \(ReminderFormatter.quoted(name, maxLength: 100)). Call reminders_list_lists to see the lists.")
        case .ambiguous(let lists):
            let options = lists.prefix(10).map { list in
                let account = list.sourceTitle.isEmpty ? "" : " in account \(ReminderFormatter.quoted(list.sourceTitle, maxLength: 60))"
                return "id \(list.id)\(account)"
            }.joined(separator: "; ")
            throw RemindersToolError("\(lists.count) lists are named \(ReminderFormatter.quoted(name, maxLength: 100)): \(options). Pass list_id to choose one.")
        }
    }
}
