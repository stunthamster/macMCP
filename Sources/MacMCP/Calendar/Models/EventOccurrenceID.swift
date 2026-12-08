import Foundation

/// Opaque identifier for one occurrence of a calendar event, as shown to the client.
///
/// EventKit's `calendarItemIdentifier` (used previously) is shared by every occurrence of a
/// recurring series, so an ID taken from a listing could not say *which* occurrence the user saw.
/// This ID combines the event's `eventIdentifier` with the occurrence's start instant:
///
/// ```
/// ev1.<base64url(eventIdentifier), no padding>.<start, whole seconds since 1970, may be negative>
/// ```
///
/// e.g. `ev1.QUJDLTEyMzpYWVo.1773583200`. The string only contains `[A-Za-z0-9._-]`.
/// Decoding is strict and canonical: anything that does not re-encode to exactly the same
/// string is rejected, so there is a single valid spelling of every ID.
struct EventOccurrenceID: Equatable, Hashable, Sendable {
    static let prefix = "ev1"
    static let maxEncodedLength = 600
    static let maxIdentifierBytes = 400

    /// EventKit `eventIdentifier` (shared by all occurrences of a series).
    let eventIdentifier: String
    /// Start of the occurrence, truncated to whole seconds since 1970.
    let startSeconds: Int64

    init(eventIdentifier: String, startSeconds: Int64) {
        self.eventIdentifier = eventIdentifier
        self.startSeconds = startSeconds
    }

    init(eventIdentifier: String, occurrenceStart: Date) {
        self.init(eventIdentifier: eventIdentifier, startSeconds: Self.seconds(occurrenceStart))
    }

    /// Whole seconds since 1970, rounded towards negative infinity.
    static func seconds(_ date: Date) -> Int64 {
        let t = date.timeIntervalSince1970.rounded(.down)
        guard t.isFinite, t > -1e15, t < 1e15 else { return 0 }
        return Int64(t)
    }

    var occurrenceStart: Date { Date(timeIntervalSince1970: TimeInterval(startSeconds)) }

    var encoded: String {
        "\(Self.prefix).\(Self.base64URLEncode(Data(eventIdentifier.utf8))).\(startSeconds)"
    }

    /// Build the client-facing ID for an event, or nil if EventKit gave no identifier
    /// (e.g. an unsaved event).
    static func encode(eventIdentifier: String?, start: Date?) -> String? {
        guard let eventIdentifier, !eventIdentifier.isEmpty, let start,
              eventIdentifier.utf8.count <= maxIdentifierBytes else { return nil }
        return EventOccurrenceID(eventIdentifier: eventIdentifier, occurrenceStart: start).encoded
    }

    /// Parse and validate a client-supplied event ID.
    /// - Throws: `CalendarError.invalidEventID` for anything that is not a canonical `ev1` ID.
    static func decode(_ value: String, parameter: String = "event_id") throws -> EventOccurrenceID {
        let invalid = CalendarError.invalidEventID(parameter: parameter)
        guard !value.isEmpty, value.utf8.count <= maxEncodedLength else { throw invalid }
        for byte in value.utf8 {
            let ok = (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A) || byte == 0x2D || byte == 0x5F || byte == 0x2E
            guard ok else { throw invalid }
        }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == prefix, !parts[1].isEmpty, !parts[2].isEmpty else { throw invalid }

        guard let data = base64URLDecode(String(parts[1])),
              data.count <= maxIdentifierBytes,
              let identifier = String(data: data, encoding: .utf8),
              !identifier.isEmpty,
              !identifier.unicodeScalars.contains(where: InputValidation.isControl) else { throw invalid }

        let secondsText = parts[2]
        let digits = secondsText.hasPrefix("-") ? secondsText.dropFirst() : secondsText[...]
        guard !digits.isEmpty, digits.count <= 12, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let seconds = Int64(secondsText) else { throw invalid }

        let id = EventOccurrenceID(eventIdentifier: identifier, startSeconds: seconds)
        // Canonical form only (rejects leading zeros, "-0", non-canonical base64 tails, …).
        guard id.encoded == value else { throw invalid }
        return id
    }

    // MARK: base64url (RFC 4648 §5, no padding)

    static func base64URLEncode(_ data: Data) -> String {
        var s = data.base64EncodedString()
        s = s.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        while s.hasSuffix("=") { s.removeLast() }
        return s
    }

    static func base64URLDecode(_ text: String) -> Data? {
        guard text.count % 4 != 1 else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if s.contains("=") { return nil }
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }
}
