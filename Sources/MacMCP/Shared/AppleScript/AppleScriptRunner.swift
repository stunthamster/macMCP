import Foundation
import Synchronization

/// Runs AppleScript source through `/usr/bin/osascript -`, one script at a time.
///
/// - The script is fed on stdin (never written to disk).
/// - `arguments` are passed as argv and arrive in the script's `on run argv` handler as a list of
///   strings — use this instead of interpolating user-controlled values into script source.
/// - stdout and stderr are drained concurrently while the script runs (no pipe-buffer deadlock).
/// - On timeout the process gets SIGTERM, then SIGKILL after `killGraceSeconds`, and the call
///   throws `AppleScriptError.timeout`.
/// - Cancelling the calling Task terminates the script the same way and throws `CancellationError`.
actor AppleScriptRunner {
    static let osascriptURL = URL(fileURLWithPath: "/usr/bin/osascript")

    let timeoutSeconds: Double
    let killGraceSeconds: Double
    let maxOutputBytes: Int

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(timeoutSeconds: Double = 30.0, killGraceSeconds: Double = 2.0, maxOutputBytes: Int = 32 * 1024 * 1024) {
        self.timeoutSeconds = timeoutSeconds
        self.killGraceSeconds = killGraceSeconds
        self.maxOutputBytes = maxOutputBytes
        // A dead osascript must not take the server down with SIGPIPE when we write its stdin.
        signal(SIGPIPE, SIG_IGN)
    }

    /// Run a script and return its stdout with surrounding whitespace/newlines trimmed.
    ///
    /// - Parameters:
    ///   - script: AppleScript source. To receive arguments, declare `on run argv … end run`.
    ///   - arguments: passed to the script as `argv` (a list of text). Must not contain NUL.
    ///   - timeout: per-call override of `timeoutSeconds`.
    func run(script: String, arguments: [String] = [], timeout: Double? = nil) async throws -> String {
        for (index, argument) in arguments.enumerated() where argument.utf8.contains(0) {
            throw AppleScriptError.invalidArgument(index: index)
        }

        await acquire()
        defer { release() }
        try Task.checkCancellation()

        let output = try await ScriptExecution.run(
            script: script,
            arguments: arguments,
            timeout: timeout ?? timeoutSeconds,
            killGrace: killGraceSeconds,
            maxOutputBytes: maxOutputBytes
        )
        return try Self.interpret(output, maxOutputBytes: maxOutputBytes)
    }

    /// Run a script whose stdout is JSON and decode it (after `sanitizeJSON`).
    func runJSON<T: Decodable>(_ type: T.Type, script: String, arguments: [String] = [], timeout: Double? = nil) async throws -> T {
        let raw = try await run(script: script, arguments: arguments, timeout: timeout)
        let sanitized = Self.sanitizeJSON(raw)
        guard let data = sanitized.data(using: .utf8) else {
            throw AppleScriptError.invalidOutput
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AppleScriptError.jsonDecodingFailed(underlying: error)
        }
    }

    // MARK: - Serialization

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume() // hand the slot to the next waiter; busy stays true
        }
    }

    // MARK: - Result interpretation

    private static func interpret(_ output: ScriptOutput, maxOutputBytes: Int) throws -> String {
        if output.cancelled { throw CancellationError() }
        if output.timedOut { throw AppleScriptError.timeout }
        if output.overflowed { throw AppleScriptError.outputTooLarge(limitBytes: maxOutputBytes) }

        let stdout = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard output.status == 0 else {
            let stderr = String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let error: AppleScriptError
            if stderr.contains("-1743") || stderr.contains("not allowed") {
                error = .permissionDenied
            } else if stderr.contains("Connection is invalid") || stderr.contains("Application isn’t running")
                        || stderr.contains("Application isn't running") || stderr.contains("(-600)") {
                error = .mailNotRunning
            } else {
                error = .executionFailed(stderr: stderr)
            }
            ServerLog.error("osascript exited with status \(output.status)\(AppleScriptError.parseErrorNumber(stderr).map { " (AppleScript error \($0))" } ?? "")")
            ServerLog.debug("osascript stderr: \(UntrustedContent.inline(stderr, maxLength: 500))")
            throw error
        }
        return stdout
    }

    // MARK: - JSON sanitization

    /// Escape any unescaped control characters in a raw JSON string from AppleScript.
    ///
    /// AppleScript's `escapeForJSON` uses text item delimiters which operate on grapheme
    /// clusters, not Unicode scalar values. When a control character (LF, CR, tab, etc.)
    /// is fused into a grapheme cluster with an adjacent combining character (e.g. U+034F),
    /// the delimiter-based replacement misses it entirely and the raw control character
    /// passes through, breaking JSON parsing.
    ///
    /// This method scans the raw output at the Unicode scalar level and replaces any
    /// unescaped control characters (U+0000-U+001F, U+007F) with their JSON escape
    /// sequences. It also escapes U+2028/U+2029 which are valid Unicode but problematic
    /// in JSON consumed by JavaScript contexts.
    ///
    /// Per RFC 8259, raw control characters are never valid anywhere in a JSON document,
    /// so this is safe to apply to the entire string without tracking JSON parse state.
    static func sanitizeJSON(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)

        var isEscaped = false
        for scalar in raw.unicodeScalars {
            if isEscaped {
                // Previous character was a backslash — this scalar is part of an
                // escape sequence, so pass it through unchanged.
                result.unicodeScalars.append(scalar)
                isEscaped = false
                continue
            }

            if scalar == "\\" {
                isEscaped = true
                result.unicodeScalars.append(scalar)
                continue
            }

            let value = scalar.value
            if value <= 0x1F || value == 0x7F {
                // Control character that should have been escaped — emit \uXXXX
                switch scalar {
                case "\n":
                    result += "\\n"
                case "\r":
                    result += "\\r"
                case "\t":
                    result += "\\t"
                default:
                    result += String(format: "\\u%04X", value)
                }
            } else if value == 0x2028 || value == 0x2029 {
                // Line/paragraph separators — valid Unicode but problematic in JSON
                result += String(format: "\\u%04X", value)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }

        return result
    }
}

// MARK: - Process execution

struct ScriptOutput: Sendable {
    var stdout = Data()
    var stderr = Data()
    var status: Int32 = 0
    var timedOut = false
    var cancelled = false
    var overflowed = false
}

/// One osascript invocation. All mutable state lives in a Mutex; callbacks arrive on arbitrary
/// threads (pipe readability handlers, the Process termination handler, Dispatch timers, and the
/// Task cancellation handler). Nothing here blocks a thread waiting for the process.
private final class ScriptExecution: @unchecked Sendable {
    private struct State {
        var output = ScriptOutput()
        var launched = false
        var exited = false
        var stdoutClosed = false
        var stderrClosed = false
        var drainExpired = false
        var terminating = false
        var finished = false
        var continuation: CheckedContinuation<ScriptOutput, Error>?
    }

    /// How long to keep waiting for pipe EOF after the process exited (a grandchild that inherited
    /// stdout could otherwise keep the pipe open forever).
    private static let drainGraceSeconds: Double = 1.0

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let state = Mutex(State())
    private let script: Data
    private let timeout: Double
    private let killGrace: Double
    private let maxOutputBytes: Int

    private init(script: String, arguments: [String], timeout: Double, killGrace: Double, maxOutputBytes: Int) {
        self.script = Data(script.utf8)
        self.timeout = timeout
        self.killGrace = killGrace
        self.maxOutputBytes = maxOutputBytes
        process.executableURL = AppleScriptRunner.osascriptURL
        process.arguments = ["-"] + arguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    static func run(script: String, arguments: [String], timeout: Double, killGrace: Double, maxOutputBytes: Int) async throws -> ScriptOutput {
        let execution = ScriptExecution(
            script: script, arguments: arguments, timeout: timeout, killGrace: killGrace, maxOutputBytes: maxOutputBytes
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                execution.start(continuation)
            }
        } onCancel: {
            execution.cancel()
        }
    }

    private func start(_ continuation: CheckedContinuation<ScriptOutput, Error>) {
        let alreadyCancelled = state.withLock { s -> Bool in
            s.continuation = continuation
            return s.output.cancelled
        }
        if alreadyCancelled {
            finish(throwing: CancellationError())
            return
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            receive(handle.availableData, isStdout: true)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            receive(handle.availableData, isStdout: false)
        }
        process.terminationHandler = { [self] process in
            processExited(status: process.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            ServerLog.error("Failed to launch osascript: \((error as NSError).domain) \((error as NSError).code)")
            finish(throwing: AppleScriptError.launchFailed)
            return
        }

        let cancelledDuringLaunch = state.withLock { s -> Bool in
            s.launched = true
            return s.output.cancelled
        }
        if cancelledDuringLaunch { terminate() }

        // Feed the script on stdin from a background thread (a large script could fill the pipe).
        let stdinHandle = stdinPipe.fileHandleForWriting
        let scriptData = script
        DispatchQueue.global(qos: .userInitiated).async {
            try? stdinHandle.write(contentsOf: scriptData) // EPIPE if osascript already died; ignored
            try? stdinHandle.close()
        }

        // Weak: a finished execution must not be kept alive (with its pipes) until the deadline.
        // `timeoutFired` is a no-op once the process has exited.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.timeoutFired()
        }
    }

    // MARK: Events

    private func receive(_ data: Data, isStdout: Bool) {
        var overflow = false
        state.withLock { s in
            if data.isEmpty {
                if isStdout { s.stdoutClosed = true } else { s.stderrClosed = true }
                return
            }
            guard !s.output.overflowed else { return }
            if s.output.stdout.count + s.output.stderr.count + data.count > maxOutputBytes {
                s.output.overflowed = true
                overflow = true
                return
            }
            if isStdout { s.output.stdout.append(data) } else { s.output.stderr.append(data) }
        }
        if data.isEmpty {
            (isStdout ? stdoutPipe : stderrPipe).fileHandleForReading.readabilityHandler = nil
            tryFinish()
        } else if overflow {
            terminate()
        }
    }

    private func processExited(status: Int32) {
        state.withLock { s in
            s.exited = true
            s.output.status = status
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.drainGraceSeconds) { [self] in
            state.withLock { $0.drainExpired = true }
            tryFinish()
        }
        tryFinish()
    }

    private func timeoutFired() {
        let shouldTerminate = state.withLock { s -> Bool in
            guard !s.exited, !s.finished else { return false }
            s.output.timedOut = true
            return true
        }
        if shouldTerminate { terminate() }
    }

    private func cancel() {
        let shouldTerminate = state.withLock { s -> Bool in
            s.output.cancelled = true
            return s.launched && !s.exited
        }
        if shouldTerminate { terminate() }
    }

    /// SIGTERM now, SIGKILL after the grace period if the process is still alive.
    private func terminate() {
        let proceed = state.withLock { s -> Bool in
            guard !s.terminating, s.launched, !s.exited else { return false }
            s.terminating = true
            return true
        }
        guard proceed else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + killGrace) { [self] in
            let stillRunning = state.withLock { !$0.exited }
            if stillRunning { kill(pid, SIGKILL) }
        }
    }

    // MARK: Completion

    private func tryFinish() {
        let result = state.withLock { s -> (CheckedContinuation<ScriptOutput, Error>, ScriptOutput)? in
            guard !s.finished, s.exited, (s.stdoutClosed && s.stderrClosed) || s.drainExpired,
                  let continuation = s.continuation else { return nil }
            s.finished = true
            s.continuation = nil
            return (continuation, s.output)
        }
        guard let (continuation, output) = result else { return }
        cleanUp()
        continuation.resume(returning: output)
    }

    private func finish(throwing error: Error) {
        let continuation = state.withLock { s -> CheckedContinuation<ScriptOutput, Error>? in
            guard !s.finished else { return nil }
            s.finished = true
            defer { s.continuation = nil }
            return s.continuation
        }
        cleanUp()
        continuation?.resume(throwing: error)
    }

    private func cleanUp() {
        let (stdoutClosed, stderrClosed) = state.withLock { ($0.stdoutClosed, $0.stderrClosed) }
        // Breaking these references releases the execution (and its pipes) once callbacks finish.
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        // Close read ends whose EOF was seen now; any other (still-referenced by a lingering
        // grandchild) is closed when this object is deallocated, avoiding a close/read race.
        if stdoutClosed { try? stdoutPipe.fileHandleForReading.close() }
        if stderrClosed { try? stderrPipe.fileHandleForReading.close() }
    }
}
