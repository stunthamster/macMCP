import Foundation

enum RateLimitError: Error, CustomStringConvertible {
    case createRateLimitExceeded
    case writeRateLimitExceeded
    case deleteRateLimitExceeded
    case lifetimeDeleteCapReached(count: Int)

    var description: String {
        switch self {
        case .createRateLimitExceeded:
            return "Rate limit exceeded: too many create operations. Please wait a minute before creating more items."
        case .writeRateLimitExceeded:
            return "Rate limit exceeded: too many update operations. Please wait a minute before making more changes."
        case .deleteRateLimitExceeded:
            return "Rate limit exceeded: too many delete operations. Please wait before deleting more items."
        case .lifetimeDeleteCapReached(let count):
            return "Safety limit reached: \(count) items have been deleted this session. Restart the server to reset."
        }
    }
}

/// Sliding-window limits on mutating operations, per server process (one instance per module).
///
/// Usage: `try await limiter.checkX()` before the operation, `await limiter.recordX()` after it
/// succeeded. Deletes take a weight so an operation that removes many items at once (e.g. a list
/// holding N reminders) can count as more than one. A weighted check passes only if the whole
/// weight fits in the remaining budget, so an operation heavier than `deleteLimit` (or than what
/// is left of `lifetimeDeleteCap`) is always refused — choose weights accordingly.
actor RateLimiter {
    private let createLimit: Int
    private let writeLimit: Int
    private let deleteLimit: Int
    private let windowSeconds: TimeInterval
    private let lifetimeDeleteCap: Int
    private let now: @Sendable () -> Date

    private var createEvents: [(time: Date, weight: Int)] = []
    private var writeEvents: [(time: Date, weight: Int)] = []
    private var deleteEvents: [(time: Date, weight: Int)] = []
    private var lifetimeDeleteCount: Int = 0

    init(
        createLimit: Int = 50,
        deleteLimit: Int = 10,
        writeLimit: Int = 60,
        windowSeconds: TimeInterval = 60,
        lifetimeDeleteCap: Int = 100,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.createLimit = createLimit
        self.deleteLimit = deleteLimit
        self.writeLimit = writeLimit
        self.windowSeconds = windowSeconds
        self.lifetimeDeleteCap = lifetimeDeleteCap
        self.now = now
    }

    // MARK: Create

    func checkCreate() throws {
        guard used(&createEvents) < createLimit else {
            throw RateLimitError.createRateLimitExceeded
        }
    }

    func recordCreate() {
        createEvents.append((now(), 1))
    }

    // MARK: Write / update

    /// For non-creating, non-deleting mutations (update, complete, flag, move…).
    func checkWrite() throws {
        guard used(&writeEvents) < writeLimit else {
            throw RateLimitError.writeRateLimitExceeded
        }
    }

    func recordWrite() {
        writeEvents.append((now(), 1))
    }

    // MARK: Delete

    func checkDelete(weight: Int = 1) throws {
        let weight = max(weight, 1)
        guard lifetimeDeleteCount + weight <= lifetimeDeleteCap else {
            throw RateLimitError.lifetimeDeleteCapReached(count: lifetimeDeleteCount)
        }
        guard used(&deleteEvents) + weight <= deleteLimit else {
            throw RateLimitError.deleteRateLimitExceeded
        }
    }

    func recordDelete(weight: Int = 1) {
        let weight = max(weight, 1)
        deleteEvents.append((now(), weight))
        lifetimeDeleteCount += weight
    }

    // MARK: Helpers

    /// Prune events outside the window and return the total weight still inside it.
    private func used(_ events: inout [(time: Date, weight: Int)]) -> Int {
        let cutoff = now().addingTimeInterval(-windowSeconds)
        events.removeAll { $0.time < cutoff }
        return events.reduce(0) { $0 + $1.weight }
    }
}
