import Foundation

extension InputValidation {
    /// Validate an event title: not empty/whitespace-only, at most 1000 characters, no control
    /// characters (titles are single-line).
    static func validateEventTitle(_ value: String, parameter: String = "title") throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.empty(parameter: parameter)
        }
        try validateString(value, parameter: parameter, maxLength: 1000)
    }
}
