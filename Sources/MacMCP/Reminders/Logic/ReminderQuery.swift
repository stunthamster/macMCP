import Foundation

/// Pure filtering, sorting, truncation and lookup over reminder snapshots.
enum ReminderQuery {
    /// A sorted, truncated result.
    struct Page: Sendable, Equatable {
        var items: [Reminder]
        /// Number of matches before truncation.
        var total: Int
        var isTruncated: Bool { items.count < total }
    }

    // MARK: Filtering

    static func filter(
        _ reminders: [Reminder],
        includeCompleted: Bool,
        dueRange: ReminderDueRange = .unbounded,
        timeZone: TimeZone = .current
    ) -> [Reminder] {
        reminders.filter { r in
            if !includeCompleted && r.isCompleted { return false }
            return dueRange.contains(r.due, timeZone: timeZone)
        }
    }

    /// Case- and diacritic-insensitive substring match on title or notes.
    static func matches(_ reminder: Reminder, query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if reminder.title.range(of: query, options: options) != nil { return true }
        if let notes = reminder.notes, notes.range(of: query, options: options) != nil { return true }
        return false
    }

    // MARK: Sorting and truncation

    /// Incomplete reminders first: by due date (earliest first, no due date last), then priority
    /// (high, medium, low, none), then newest created first. Completed reminders after them,
    /// most recently completed first. Ties are broken by id so the order is stable.
    static func sorted(_ reminders: [Reminder], timeZone: TimeZone = .current) -> [Reminder] {
        // Precompute instants once.
        let keyed = reminders.map { r in (r, r.due.flatMap { ReminderDates.instant(of: $0, timeZone: timeZone) }) }
        return keyed.sorted { lhs, rhs in
            let (a, aDue) = lhs
            let (b, bDue) = rhs
            if a.isCompleted != b.isCompleted { return !a.isCompleted }
            if a.isCompleted {
                switch (a.completionDate, b.completionDate) {
                case let (x?, y?) where x != y: return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                default: return a.id < b.id
                }
            }
            switch (aDue, bDue) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: break
            }
            let pa = priorityRank(a.priority), pb = priorityRank(b.priority)
            if pa != pb { return pa < pb }
            switch (a.creationDate, b.creationDate) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.id < b.id
            }
        }.map(\.0)
    }

    /// 0 high, 1 medium, 2 low, 3 none.
    static func priorityRank(_ priority: Int) -> Int {
        switch priority {
        case 1...4: return 0
        case 5: return 1
        case 6...9: return 2
        default: return 3
        }
    }

    /// Sort, then keep the first `limit`.
    static func page(_ reminders: [Reminder], limit: Int, timeZone: TimeZone = .current) -> Page {
        let ordered = sorted(reminders, timeZone: timeZone)
        return Page(items: Array(ordered.prefix(max(limit, 0))), total: ordered.count)
    }

    // MARK: Lists

    /// Count reminders per list id.
    static func countsByList(_ reminders: [Reminder]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for r in reminders { counts[r.listID, default: 0] += 1 }
        return counts
    }

    /// Lists sorted by title (Finder-like order), then account, then id.
    static func sortedLists(_ lists: [ReminderList]) -> [ReminderList] {
        lists.sorted { a, b in
            let byTitle = a.title.localizedStandardCompare(b.title)
            if byTitle != .orderedSame { return byTitle == .orderedAscending }
            let bySource = a.sourceTitle.localizedStandardCompare(b.sourceTitle)
            if bySource != .orderedSame { return bySource == .orderedAscending }
            return a.id < b.id
        }
    }

    enum ListResolution: Sendable, Equatable {
        case found(ReminderList)
        case notFound
        case ambiguous([ReminderList])
    }

    /// Resolve a list by name: an exact (case-sensitive) title match wins; otherwise a
    /// case-insensitive match. More than one match at the deciding level is ambiguous.
    static func resolveList(named name: String, in lists: [ReminderList]) -> ListResolution {
        let exact = lists.filter { $0.title == name }
        if exact.count == 1 { return .found(exact[0]) }
        if exact.count > 1 { return .ambiguous(sortedLists(exact)) }

        let wanted = name.trimmingCharacters(in: .whitespaces)
        let loose = lists.filter {
            $0.title.trimmingCharacters(in: .whitespaces).compare(wanted, options: [.caseInsensitive]) == .orderedSame
        }
        if loose.count == 1 { return .found(loose[0]) }
        if loose.count > 1 { return .ambiguous(sortedLists(loose)) }
        return .notFound
    }
}

/// Guard for `reminders_delete_list`, which permanently deletes every reminder in the list.
///
/// A non-empty list is only deleted when the caller passes `expected_reminder_count` equal to the
/// list's actual number of reminders (incomplete + completed). A blind call fails and reports the
/// real count, so the model has to surface it to the user before retrying. The delete is also
/// weighted in the rate limiter by the number of reminders it removes, capped at `maxWeight`
/// (the shared limiter's default per-minute delete budget; it refuses any heavier weight).
enum ReminderListDeletionGuard {
    static let maxWeight = 10

    enum Decision: Sendable, Equatable {
        case proceed(weight: Int)
        case refuse(String)
    }

    static func weight(forReminderCount count: Int) -> Int {
        min(max(count, 1), maxWeight)
    }

    static func evaluate(listTitle: String, incomplete: Int, completed: Int, expected: Int?) -> Decision {
        let total = incomplete + completed
        if total == 0 && (expected == nil || expected == 0) {
            return .proceed(weight: 1)
        }
        let what = "List \(ReminderFormatter.quoted(listTitle, maxLength: 100)) contains \(total) reminder(s) (\(incomplete) incomplete, \(completed) completed); deleting the list permanently deletes all of them."
        let how = "Tell the user the list name and how many reminders will be lost, get their explicit confirmation, and only then call again with expected_reminder_count=\(total)."
        guard let expected else {
            return .refuse("Nothing was deleted: expected_reminder_count is required for a non-empty list. \(what) \(how)")
        }
        guard expected == total else {
            return .refuse("Nothing was deleted: expected_reminder_count is \(expected), but the actual count differs. \(what) \(how)")
        }
        return .proceed(weight: weight(forReminderCount: total))
    }
}
