import Foundation

/// Diagnostic logging to stderr (stdout carries the MCP protocol and must never be written to).
enum ServerLog {
    /// Set `MACMCP_DEBUG=1` in the server's environment to enable `debug` output.
    static let debugEnabled = ProcessInfo.processInfo.environment["MACMCP_DEBUG"] == "1"

    static func error(_ message: String) {
        write("[macMCP] \(message)")
    }

    static func info(_ message: String) {
        write("[macMCP] \(message)")
    }

    /// Only emitted when `MACMCP_DEBUG=1`. May contain sanitized excerpts of local data.
    static func debug(_ message: @autoclosure () -> String) {
        guard debugEnabled else { return }
        write("[macMCP debug] \(message())")
    }

    static func write(_ line: String) {
        try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
    }
}

/// Audit trail of mutating tool calls, written to stderr.
///
/// The API is shaped so that titles, notes, names and other content cannot be logged by accident:
/// only the tool name, opaque identifiers (filtered to identifier characters), the *names* of
/// fields that were touched, and small typed attributes (numbers, booleans, short enum-like tokens).
///
/// Example:
/// ```swift
/// AuditLog.record("reminders_update_reminder", ids: ["id": reminderID], fields: updatedFields)
/// AuditLog.record("reminders_delete_list", ids: ["id": listID], attributes: ["reminder_count": .int(n)])
/// ```
enum AuditLog {
    enum Attribute: Sendable {
        case int(Int)
        case bool(Bool)
        /// A short enum-like token such as "future" or "high"; reduced to [a-z0-9_-], max 32 chars.
        case token(String)

        var rendered: String {
            switch self {
            case .int(let v): return String(v)
            case .bool(let v): return v ? "true" : "false"
            case .token(let v): return AuditLog.filter(v.lowercased(), allowed: "abcdefghijklmnopqrstuvwxyz0123456789_-", max: 32)
            }
        }
    }

    static func record(
        _ tool: String,
        ids: KeyValuePairs<String, String> = [:],
        fields: [String] = [],
        attributes: KeyValuePairs<String, Attribute> = [:]
    ) {
        let timestamp = Date().formatted(.iso8601)
        ServerLog.write("[macMCP \(timestamp)] AUDIT \(line(tool, ids: ids, fields: fields, attributes: attributes))")
    }

    /// The audit line without timestamp prefix (exposed for tests).
    static func line(
        _ tool: String,
        ids: KeyValuePairs<String, String> = [:],
        fields: [String] = [],
        attributes: KeyValuePairs<String, Attribute> = [:]
    ) -> String {
        var parts = [filter(tool, allowed: "abcdefghijklmnopqrstuvwxyz0123456789_", max: 64)]
        for (key, value) in ids {
            parts.append("\(key)=\(filter(value, allowed: idCharacters, max: 200))")
        }
        if !fields.isEmpty {
            let names = fields.map { filter($0, allowed: "abcdefghijklmnopqrstuvwxyz0123456789_", max: 40) }
            parts.append("fields=\(names.joined(separator: ","))")
        }
        for (key, value) in attributes {
            parts.append("\(key)=\(value.rendered)")
        }
        return parts.joined(separator: " ")
    }

    private static let idCharacters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-:/=+_."

    fileprivate static func filter(_ value: String, allowed: String, max: Int) -> String {
        let allowedSet = Set(allowed.unicodeScalars)
        var out = String.UnicodeScalarView()
        for scalar in value.unicodeScalars.prefix(max) {
            out.append(allowedSet.contains(scalar) ? scalar : "?")
        }
        return String(out)
    }
}
