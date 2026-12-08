import Foundation

/// Decides what happens to a reminder's alarms when its due date or remind date changes.
/// Pure logic; `EventKitStore` applies the plan to the `EKReminder`.
///
/// Rules:
/// - Create: an explicit `remind_date` adds one alert there. Otherwise a *timed* due date adds an
///   alert at the due time (the "implicit" alert). An all-day due date adds no alert.
/// - Update with `remind_date` set: all existing alerts are replaced by one at that time.
///   With `remind_date` "clear": all alerts are removed.
/// - Update of `due_date` without `remind_date`: an absolute alert that fires at the old due
///   time (within `matchTolerance`) is the implicit one and follows the due date — moved to the
///   new due time, or removed when the due date is cleared or becomes all-day. Alerts at other
///   times, relative alerts and location alerts are left alone. If the reminder had no alerts
///   and no timed due date, setting a timed due date adds an alert at that time (as on create).
enum ReminderAlarmPlanner {
    enum Action: Sendable, Equatable {
        case keep
        case remove
        case moveTo(Date)
    }

    struct Plan: Sendable, Equatable {
        /// One action per existing alarm, in the same order.
        var actions: [Action]
        /// A new absolute alarm to add.
        var add: Date?
        /// Server-written explanations for the tool result.
        var notes: [String]

        var changesAlarms: Bool { add != nil || actions.contains { $0 != .keep } }
    }

    /// Alerts this close to the old due time count as the implicit due-time alert.
    static let matchTolerance: TimeInterval = 60

    /// The single alert to add when creating a reminder, if any.
    static func alarmForCreate(due: ReminderDueSpec?, remindDate: Date?) -> Date? {
        if let remindDate { return remindDate }
        if let due, !due.isAllDay { return due.instant }
        return nil
    }

    /// - Parameters:
    ///   - oldTimedDue: the current due time, or nil if there is no due date or it is all-day.
    ///   - alarms: the reminder's current alarms.
    static func planForUpdate(
        oldTimedDue: Date?,
        alarms: [ReminderAlarmInfo],
        due: ReminderDueChange,
        remind: ReminderRemindChange
    ) -> Plan {
        let keepAll = Plan(actions: alarms.map { _ in .keep }, add: nil, notes: [])

        switch remind {
        case .set(let date):
            return Plan(actions: alarms.map { _ in .remove }, add: date, notes: [])
        case .clear:
            return Plan(actions: alarms.map { _ in .remove }, add: nil, notes: [])
        case .unchanged:
            break
        }

        let implicit: [Bool] = alarms.map { alarm in
            guard let oldTimedDue, !alarm.isLocationBased, let at = alarm.absoluteDate else { return false }
            return abs(at.timeIntervalSince(oldTimedDue)) < matchTolerance
        }
        let implicitCount = implicit.filter { $0 }.count
        let otherAbsoluteCount = zip(alarms, implicit).filter { alarm, isImplicit in
            !isImplicit && !alarm.isLocationBased && alarm.absoluteDate != nil
        }.count
        let keptNote = otherAbsoluteCount > 0
            ? "Kept \(otherAbsoluteCount) alert(s) set for other times; pass remind_date to replace them."
            : nil

        switch due {
        case .unchanged:
            return keepAll

        case .clear:
            guard implicitCount > 0 else { return Plan(actions: keepAll.actions, add: nil, notes: keptNote.map { [$0] } ?? []) }
            var notes = ["Removed the alert at the old due time because the due date was cleared."]
            if let keptNote { notes.append(keptNote) }
            return Plan(actions: implicit.map { $0 ? .remove : .keep }, add: nil, notes: notes)

        case .set(let spec):
            if spec.isAllDay {
                guard implicitCount > 0 else { return Plan(actions: keepAll.actions, add: nil, notes: keptNote.map { [$0] } ?? []) }
                var notes = ["Removed the alert at the old due time: all-day reminders get no automatic alert. Pass remind_date to set one."]
                if let keptNote { notes.append(keptNote) }
                return Plan(actions: implicit.map { $0 ? .remove : .keep }, add: nil, notes: notes)
            }
            if implicitCount > 0 {
                // Move the first implicit alert; drop duplicates of it.
                var moved = false
                let actions: [Action] = implicit.map { isImplicit in
                    guard isImplicit else { return .keep }
                    if moved { return .remove }
                    moved = true
                    return .moveTo(spec.instant)
                }
                var notes = ["Moved the alert from the old due time to the new due time."]
                if let keptNote { notes.append(keptNote) }
                return Plan(actions: actions, add: nil, notes: notes)
            }
            if oldTimedDue == nil && alarms.isEmpty {
                return Plan(actions: [], add: spec.instant, notes: ["Added an alert at the due time."])
            }
            return Plan(actions: keepAll.actions, add: nil, notes: keptNote.map { [$0] } ?? [])
        }
    }
}
