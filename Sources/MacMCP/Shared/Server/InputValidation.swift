import Foundation

enum InputValidation {
    enum ValidationError: Error, CustomStringConvertible {
        case containsControlCharacters(parameter: String)
        case tooLong(parameter: String, maxLength: Int)
        /// A required value was empty (or whitespace only).
        case empty(parameter: String)
        /// A required parameter was not supplied.
        case missing(parameter: String)
        /// A date string could not be parsed. See `InputValidation.parseDate`.
        case invalidDate(parameter: String)
        /// A value was not one of the allowed values.
        case invalidValue(parameter: String, allowed: [String])
        /// A URL was rejected; `reason` is a short fixed explanation (never echoes the input).
        case invalidURL(parameter: String, reason: String)
        /// An opaque identifier contained characters outside the allowed set.
        case invalidIdentifier(parameter: String)

        var description: String {
            switch self {
            case .containsControlCharacters(let param):
                return "'\(param)' contains invalid characters (control characters or newlines are not allowed)"
            case .tooLong(let param, let maxLength):
                return "'\(param)' exceeds maximum length of \(maxLength) characters"
            case .empty(let param):
                return "'\(param)' must not be empty"
            case .missing(let param):
                return "'\(param)' is required"
            case .invalidDate(let param):
                return "'\(param)' is not a valid date. Use ISO 8601: '2026-03-15T14:00:00' or '2026-03-15T14:00' (local time), '2026-03-15T14:00:00+01:00' or '...Z' (explicit offset), or '2026-03-15' (date only)"
            case .invalidValue(let param, let allowed):
                return "'\(param)' has an invalid value. Allowed values: \(allowed.map { "'\($0)'" }.joined(separator: ", "))"
            case .invalidURL(let param, let reason):
                return "'\(param)' is not an acceptable URL: \(reason)"
            case .invalidIdentifier(let param):
                return "'\(param)' is not a valid identifier"
            }
        }
    }

    /// Validate a string input, rejecting control characters that could enable AppleScript injection.
    static func validateString(_ value: String, parameter: String, maxLength: Int = 500) throws {
        guard value.count <= maxLength else {
            throw ValidationError.tooLong(parameter: parameter, maxLength: maxLength)
        }
        for scalar in value.unicodeScalars where isControl(scalar) {
            throw ValidationError.containsControlCharacters(parameter: parameter)
        }
    }

    /// Validate an EventKit calendar, list, reminder or event ID (opaque UUID-like string).
    static func validateCalendarID(_ value: String, parameter: String) throws {
        guard !value.isEmpty else {
            throw ValidationError.empty(parameter: parameter)
        }
        guard value.count <= 200 else {
            throw ValidationError.tooLong(parameter: parameter, maxLength: 200)
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-:/=+"))
        for scalar in value.unicodeScalars {
            guard allowed.contains(scalar) else {
                throw ValidationError.invalidIdentifier(parameter: parameter)
            }
        }
    }

    /// Validate multi-line free text (notes) — allows LF and CR but rejects other control characters.
    static func validateNotes(_ value: String, parameter: String = "notes") throws {
        guard value.count <= 10_000 else {
            throw ValidationError.tooLong(parameter: parameter, maxLength: 10_000)
        }
        for scalar in value.unicodeScalars {
            if scalar.value == 0x0A || scalar.value == 0x0D { continue }
            if isControl(scalar) {
                throw ValidationError.containsControlCharacters(parameter: parameter)
            }
        }
    }

    /// Escape a string for safe embedding in an AppleScript string literal.
    /// Handles the two AppleScript escape sequences: \\ and \"
    ///
    /// Prefer passing user values as script arguments (`AppleScriptRunner.run(script:arguments:)`)
    /// instead of interpolating them into script source.
    static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Sanitize untrusted text (email subjects, senders, bodies, event titles, etc.)
    /// for safe embedding in MCP tool result output.
    ///
    /// Strips control characters, zero-width characters, and other problematic Unicode
    /// that can break JSON serialization when nested through multiple layers
    /// (MCP JSON-RPC → Claude API → client output). Newlines and tabs are kept; use
    /// `UntrustedContent.inline(_:)` for single-line fields.
    ///
    /// ZWJ (U+200D) and ZWNJ (U+200C) are deliberately kept: they are required by emoji
    /// sequences and by several scripts (e.g. Persian, Indic).
    static func sanitizeOutputText(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)

        for scalar in text.unicodeScalars {
            let v = scalar.value
            switch v {
            // Allow newline and tab (needed for formatted output)
            case 0x0A, 0x09:
                result.unicodeScalars.append(scalar)
            // Strip all other C0 control characters (U+0000–U+001F)
            case 0x00...0x1F:
                continue
            // Strip DEL
            case 0x7F:
                continue
            // Strip C1 control characters (U+0080–U+009F)
            case 0x80...0x9F:
                continue
            // Replace line/paragraph separators with newline
            case 0x2028, 0x2029:
                result.append("\n")
            // Strip zero-width and invisible formatting characters
            case 0x200B, // zero-width space
                 0x034F, // combining grapheme joiner
                 0xFEFF, // BOM / zero-width no-break space
                 0xFFFC, // object replacement character
                 0xFFFD: // replacement character
                continue
            default:
                result.unicodeScalars.append(scalar)
            }
        }

        return result
    }

    /// C0 controls, DEL and C1 controls.
    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v)
    }
}
