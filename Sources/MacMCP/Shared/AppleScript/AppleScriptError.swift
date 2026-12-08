import Foundation

/// Errors from `AppleScriptRunner`.
///
/// `description` is returned to the model and therefore never contains raw script output or
/// stderr text (which can include untrusted email content). Raw stderr is kept on
/// `executionFailed` for local diagnostics only.
enum AppleScriptError: Error, CustomStringConvertible {
    case permissionDenied
    case mailNotRunning
    /// osascript exited non-zero. `stderr` is NOT shown in `description`; see `errorNumber`.
    case executionFailed(stderr: String)
    /// The script exceeded its time limit and was terminated.
    case timeout
    case invalidOutput
    /// Output was not valid JSON for the expected type. `underlying` is a `DecodingError`.
    case jsonDecodingFailed(underlying: Error)
    /// stdout + stderr exceeded the runner's byte limit; the script was terminated.
    case outputTooLarge(limitBytes: Int)
    /// A script argument cannot be passed to osascript (it contains a NUL character).
    case invalidArgument(index: Int)
    /// /usr/bin/osascript could not be started.
    case launchFailed

    var description: String {
        switch self {
        case .permissionDenied:
            return "Automation permission denied. Grant access in System Settings > Privacy & Security > Automation: allow the app running this server (e.g. Claude or your terminal) to control Mail."
        case .mailNotRunning:
            return "Mail.app is not running and could not be launched."
        case .executionFailed:
            if let number = errorNumber {
                return "AppleScript execution failed (error \(number)\(Self.explanation(for: number).map { ": \($0)" } ?? ""))."
            }
            return "AppleScript execution failed."
        case .timeout:
            return "AppleScript execution timed out."
        case .invalidOutput:
            return "AppleScript returned unexpected output."
        case .jsonDecodingFailed(let underlying):
            return "AppleScript returned data in an unexpected format (\(Self.decodingSummary(underlying)))."
        case .outputTooLarge(let limit):
            return "AppleScript output exceeded the \(limit / (1024 * 1024)) MiB limit."
        case .invalidArgument(let index):
            return "AppleScript argument \(index) contains a NUL character."
        case .launchFailed:
            return "Could not start /usr/bin/osascript."
        }
    }

    /// The AppleScript/Apple Event error number from osascript's stderr (e.g. -1728), if present.
    var errorNumber: Int? {
        guard case .executionFailed(let stderr) = self else { return nil }
        return Self.parseErrorNumber(stderr)
    }

    /// osascript reports errors as "…: execution error: <message> (-1728)". Extract the number.
    static func parseErrorNumber(_ stderr: String) -> Int? {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") else { return nil }
        let inner = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
        return Int(inner)
    }

    private static func explanation(for number: Int) -> String? {
        switch number {
        case -1728: return "the referenced object (e.g. account, mailbox or message) was not found"
        case -1719: return "invalid index"
        case -1700: return "type conversion failed"
        case -1708: return "the application did not understand the request"
        case -1712: return "the application did not respond in time"
        case -1743: return "not authorized to send Apple events"
        case -600: return "the application is not running"
        case -10004: return "privilege violation"
        case -2740, -2741: return "script syntax error"
        case -128: return "cancelled"
        default: return nil
        }
    }

    /// Kind and coding path of a DecodingError, without any of the decoded data.
    private static func decodingSummary(_ error: Error) -> String {
        guard let decodingError = error as? DecodingError else { return "decoding failed" }
        func path(_ context: DecodingError.Context) -> String {
            let p = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return p.isEmpty ? "" : " at '\(p)'"
        }
        switch decodingError {
        case .typeMismatch(_, let c): return "type mismatch\(path(c))"
        case .valueNotFound(_, let c): return "missing value\(path(c))"
        case .keyNotFound(let key, let c): return "missing key '\(key.stringValue)'\(path(c))"
        case .dataCorrupted(let c): return "invalid JSON\(path(c))"
        @unknown default: return "decoding failed"
        }
    }
}
