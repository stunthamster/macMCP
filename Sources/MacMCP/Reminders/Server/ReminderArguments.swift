import Foundation
import MCP

/// An error raised inside the Reminders module whose message is safe to return to the model.
/// `RemindersModule.handle` turns it into an error result (the shared host only maps shared error
/// types). Messages are server-written; any untrusted text in them is quoted and sanitized.
struct RemindersToolError: Error, CustomStringConvertible, Equatable {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Typed, strict access to tool arguments.
///
/// Unknown parameter names are rejected (the schemas say `additionalProperties: false`), and a
/// parameter of the wrong JSON type is an error instead of being silently ignored. JSON `null`
/// counts as "not supplied".
struct ReminderArguments {
    private let values: [String: Value]

    init(_ arguments: [String: Value]?, allowed: Set<String>) throws {
        let values = arguments ?? [:]
        let unknown = values.keys.filter { !allowed.contains($0) }.sorted()
        if let first = unknown.first {
            let name = UntrustedContent.inline(first, maxLength: 60)
            let list = allowed.sorted().joined(separator: ", ")
            throw RemindersToolError("Unknown parameter '\(name)'. Allowed parameters: \(list.isEmpty ? "none" : list).")
        }
        self.values = values.filter { if case .null = $0.value { return false } else { return true } }
    }

    func has(_ key: String) -> Bool { values[key] != nil }

    func string(_ key: String) throws -> String? {
        guard let value = values[key] else { return nil }
        guard case .string(let s) = value else { throw RemindersToolError("'\(key)' must be a string.") }
        return s
    }

    func requiredString(_ key: String) throws -> String {
        guard let s = try string(key) else { throw InputValidation.ValidationError.missing(parameter: key) }
        return s
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = values[key] else { return nil }
        guard case .bool(let b) = value else { throw RemindersToolError("'\(key)' must be a boolean (true or false).") }
        return b
    }

    func int(_ key: String) throws -> Int? {
        guard let value = values[key] else { return nil }
        switch value {
        case .int(let i):
            return i
        case .double(let d) where d.isFinite && d == d.rounded(.towardZero) && abs(d) < 1e15:
            return Int(d)
        default:
            throw RemindersToolError("'\(key)' must be an integer.")
        }
    }

    /// An integer in `range`, or `defaultValue` when absent.
    func int(_ key: String, in range: ClosedRange<Int>, default defaultValue: Int) throws -> Int {
        guard let i = try int(key) else { return defaultValue }
        guard range.contains(i) else {
            throw RemindersToolError("'\(key)' must be between \(range.lowerBound) and \(range.upperBound).")
        }
        return i
    }
}
