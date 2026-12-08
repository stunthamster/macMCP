import Foundation

// `validateCalendarID`, `validateNotes`, `validateURL` and date parsing are shared with Calendar
// and live in Shared/. Reminders-specific rules are namespaced here to avoid clashing with
// other domains' `InputValidation` extensions.

enum ReminderValidation {
    typealias ValidationError = InputValidation.ValidationError

    static let maxTitleLength = 1000
    static let maxListNameLength = 500

    /// A reminder title: not blank, single line, at most `maxTitleLength` characters.
    static func title(_ value: String, parameter: String = "title") throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.empty(parameter: parameter)
        }
        try InputValidation.validateString(value, parameter: parameter, maxLength: maxTitleLength)
    }

    /// A list name (for create or lookup): not blank, single line, at most `maxListNameLength`.
    static func listName(_ value: String, parameter: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.empty(parameter: parameter)
        }
        try InputValidation.validateString(value, parameter: parameter, maxLength: maxListNameLength)
    }

    // MARK: Priority

    static let priorityValues = ["none", "low", "medium", "high"]

    /// Map a priority name to the EventKit value (none 0, high 1, medium 5, low 9).
    /// Case-insensitive; anything else is rejected.
    static func priority(_ value: String, parameter: String = "priority") throws -> Int {
        switch value.lowercased() {
        case "none": return 0
        case "high": return 1
        case "medium": return 5
        case "low": return 9
        default: throw ValidationError.invalidValue(parameter: parameter, allowed: priorityValues)
        }
    }

    /// EventKit priority 0…9 to a name (1–4 high, 5 medium, 6–9 low, otherwise none).
    static func priorityLabel(_ priority: Int) -> String {
        switch priority {
        case 1...4: return "high"
        case 5: return "medium"
        case 6...9: return "low"
        default: return "none"
        }
    }
}
