import Foundation
import MCP

/// Validation failures specific to Mail tool arguments. `MailModule.handle` turns these into
/// "Validation error: …" tool results (the host only knows the shared error types).
/// Descriptions never echo argument values, only parameter names (sanitized).
enum MailInputError: Error, CustomStringConvertible, Equatable {
    case unknownParameter(name: String, allowed: [String])
    case wrongType(parameter: String, expected: String)
    case outOfRange(parameter: String, min: Int, max: Int)
    case invalid(parameter: String, reason: String)

    var description: String {
        switch self {
        case .unknownParameter(let name, let allowed):
            let list = allowed.isEmpty ? "none" : allowed.map { "'\($0)'" }.joined(separator: ", ")
            return "unknown parameter '\(UntrustedContent.inline(name, maxLength: 60))'. Allowed parameters: \(list)"
        case .wrongType(let parameter, let expected):
            return "'\(parameter)' must be \(expected)"
        case .outOfRange(let parameter, let min, let max):
            return "'\(parameter)' must be between \(min) and \(max)"
        case .invalid(let parameter, let reason):
            return "'\(parameter)' \(reason)"
        }
    }
}

/// Typed access to a tool's arguments with the checks the schemas promise.
struct MailArguments {
    static let maxNameLength = 500
    static let maxQueryLength = 200

    private let values: [String: Value]

    /// Rejects any key not in `allowed` (the tool schema's properties).
    init(_ arguments: [String: Value]?, allowed: Set<String>) throws {
        let values = arguments ?? [:]
        for key in values.keys.sorted() where !allowed.contains(key) {
            throw MailInputError.unknownParameter(name: key, allowed: allowed.sorted())
        }
        self.values = values
    }

    private func present(_ key: String) -> Value? {
        guard let value = values[key] else { return nil }
        if case .null = value { return nil }
        return value
    }

    // MARK: Strings

    /// A required single-line string: non-empty after trimming, no control characters.
    func requiredString(_ key: String, maxLength: Int = maxNameLength) throws -> String {
        guard let value = present(key) else { throw InputValidation.ValidationError.missing(parameter: key) }
        guard let string = value.stringValue else { throw MailInputError.wrongType(parameter: key, expected: "a string") }
        guard !string.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw InputValidation.ValidationError.empty(parameter: key)
        }
        try InputValidation.validateString(string, parameter: key, maxLength: maxLength)
        return string
    }

    /// An optional single-line string; empty or whitespace-only counts as absent.
    func optionalString(_ key: String, maxLength: Int = maxNameLength) throws -> String? {
        guard let value = present(key) else { return nil }
        guard let string = value.stringValue else { throw MailInputError.wrongType(parameter: key, expected: "a string") }
        if string.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        try InputValidation.validateString(string, parameter: key, maxLength: maxLength)
        return string
    }

    /// Optional multi-line text (LF, CR and tab allowed), capped at `maxLength` characters.
    func optionalText(_ key: String, maxLength: Int) throws -> String? {
        guard let value = present(key) else { return nil }
        guard let string = value.stringValue else { throw MailInputError.wrongType(parameter: key, expected: "a string") }
        guard string.count <= maxLength else {
            throw InputValidation.ValidationError.tooLong(parameter: key, maxLength: maxLength)
        }
        for scalar in string.unicodeScalars where InputValidation.isControl(scalar) {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" { continue }
            throw InputValidation.ValidationError.containsControlCharacters(parameter: key)
        }
        return string
    }

    /// An optional array of single-line strings.
    func stringArray(_ key: String, maxCount: Int, maxLength: Int) throws -> [String] {
        guard let value = present(key) else { return [] }
        guard case .array(let items) = value else {
            throw MailInputError.wrongType(parameter: key, expected: "an array of strings")
        }
        guard items.count <= maxCount else {
            throw MailInputError.invalid(parameter: key, reason: "may contain at most \(maxCount) entries")
        }
        return try items.map { item in
            guard let string = item.stringValue else {
                throw MailInputError.wrongType(parameter: key, expected: "an array of strings")
            }
            try InputValidation.validateString(string, parameter: key, maxLength: maxLength)
            return string.trimmingCharacters(in: .whitespaces)
        }
    }

    // MARK: Numbers and booleans

    func int(_ key: String, default defaultValue: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = present(key) else { return defaultValue }
        return try checkedInt(value, key: key, range: range)
    }

    func requiredInt(_ key: String, range: ClosedRange<Int>) throws -> Int {
        guard let value = present(key) else { throw InputValidation.ValidationError.missing(parameter: key) }
        return try checkedInt(value, key: key, range: range)
    }

    private func checkedInt(_ value: Value, key: String, range: ClosedRange<Int>) throws -> Int {
        guard let int = value.intValue else { throw MailInputError.wrongType(parameter: key, expected: "an integer") }
        guard range.contains(int) else {
            throw MailInputError.outOfRange(parameter: key, min: range.lowerBound, max: range.upperBound)
        }
        return int
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let value = present(key) else { return nil }
        if let bool = value.boolValue { return bool }
        if let string = value.stringValue {
            switch string.lowercased() {
            case "true": return true
            case "false": return false
            default: break
            }
        }
        throw MailInputError.wrongType(parameter: key, expected: "a boolean")
    }

    func bool(_ key: String, default defaultValue: Bool) throws -> Bool {
        try optionalBool(key) ?? defaultValue
    }

    func requiredBool(_ key: String) throws -> Bool {
        guard let bool = try optionalBool(key) else { throw InputValidation.ValidationError.missing(parameter: key) }
        return bool
    }

    // MARK: Enums and dates

    func requiredEnum<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type) throws -> T where T.RawValue == String {
        guard let value = present(key) else { throw InputValidation.ValidationError.missing(parameter: key) }
        guard let string = value.stringValue, let parsed = T(rawValue: string.lowercased()) else {
            throw InputValidation.ValidationError.invalidValue(parameter: key, allowed: T.allCases.map(\.rawValue))
        }
        return parsed
    }

    func optionalDate(_ key: String) throws -> ParsedDate? {
        guard let value = present(key) else { return nil }
        guard let string = value.stringValue else { throw MailInputError.wrongType(parameter: key, expected: "a date string") }
        if string.isEmpty { return nil }
        return try InputValidation.parseDate(string, parameter: key)
    }
}

/// Mail message ids are positive integers (Mail's library row id).
enum MailMessageIDRange {
    static let range = 1...999_999_999
}
