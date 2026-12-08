import Foundation

/// Pure text helpers for Mail output (no Mail access; unit-tested).
enum MailText {
    // MARK: Body

    /// Light normalisation of a plain-text body from Mail's `content` property.
    ///
    /// `content` is already plain text, so no tag stripping or entity decoding is done (that used
    /// to delete legitimate text such as `<name@example.com>` or `a < b > c`). Only harmless
    /// whitespace changes: CRLF/CR → LF, trailing spaces/tabs removed from each line, runs of 3+
    /// newlines collapsed to 2, U+FFFC attachment placeholders removed, leading/trailing blank
    /// space trimmed.
    static func normalizeBody(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        s = s.replacingOccurrences(of: "\u{FFFC}", with: "")
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            var end = line.endIndex
            while end > line.startIndex {
                let before = line.index(before: end)
                guard line[before] == " " || line[before] == "\t" else { break }
                end = before
            }
            return line[line.startIndex..<end]
        }
        var out = ""
        out.reserveCapacity(s.count)
        var blankRun = 0
        for (index, line) in lines.enumerated() {
            if line.isEmpty {
                blankRun += 1
                if blankRun >= 2 { continue } // at most one empty line in a row (= 2 newlines)
            } else {
                blankRun = 0
            }
            if index > 0 { out += "\n" }
            out += line
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Paging

    struct BodyPage: Equatable {
        /// The characters of this page.
        let text: Substring
        /// Character offset of the first character of `text` in the whole body.
        let start: Int
        /// Character offset just past the end of `text`.
        let end: Int
        /// Total characters in the (normalised) body.
        let total: Int

        var hasMore: Bool { end < total }
        var nextOffset: Int? { hasMore ? end : nil }
    }

    static let defaultPageLength = 10_000
    static let maxPageLength = 50_000

    /// The slice `[offset, offset + maxLength)` of `body`, counted in Characters.
    /// An offset past the end yields an empty page at `total`.
    static func page(_ body: String, offset: Int, maxLength: Int) -> BodyPage {
        let total = body.count
        let start = min(max(offset, 0), total)
        let length = max(maxLength, 0)
        let startIndex = body.index(body.startIndex, offsetBy: start)
        let endIndex = body.index(startIndex, offsetBy: length, limitedBy: body.endIndex) ?? body.endIndex
        let text = body[startIndex..<endIndex]
        return BodyPage(text: text, start: start, end: start + text.count, total: total)
    }

    // MARK: Message link

    /// Characters left unescaped in a `message://` link (RFC 3986 unreserved + "@").
    private static let messageIDAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~@")
        return set
    }()

    /// The RFC 5322 Message-ID without surrounding whitespace or angle brackets, or nil if it is
    /// empty, longer than 998 characters, or contains whitespace or control characters.
    static func bareMessageID(_ raw: String?) -> String? {
        guard var id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        if id.hasPrefix("<") { id.removeFirst() }
        if id.hasSuffix(">") { id.removeLast() }
        guard !id.isEmpty, id.count <= 998 else { return nil }
        for scalar in id.unicodeScalars {
            if scalar.properties.isWhitespace || InputValidation.isControl(scalar) || scalar == "<" || scalar == ">" {
                return nil
            }
        }
        return id
    }

    /// `message://%3C<percent-encoded id>%3E`, which opens the message in Mail.
    static func messageURL(messageID raw: String?) -> String? {
        guard let id = bareMessageID(raw),
              let encoded = id.addingPercentEncoding(withAllowedCharacters: messageIDAllowed) else { return nil }
        return "message://%3C\(encoded)%3E"
    }

    // MARK: Dates

    /// Convert an AppleScript «class isot» string (local wall-clock time, no offset) to local time
    /// with numeric offset via the shared formatter. Returns nil for nil/unparseable input.
    static func formatDate(_ isot: String?, timeZone: TimeZone = .current) -> String? {
        guard let isot, !isot.isEmpty,
              let parsed = try? InputValidation.parseDate(isot, parameter: "date", timeZone: timeZone) else { return nil }
        return DateFormatting.dateTime(parsed.date, timeZone: timeZone)
    }

    // MARK: Sizes

    static func byteCount(_ bytes: Int?) -> String? {
        guard let bytes, bytes >= 0 else { return nil }
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.1f MB", kb / 1024)
    }

    // MARK: Addresses

    /// Loose email address check for drafts: one "@", non-empty local part (≤ 64), a domain with
    /// a dot that does not start or end with "." or "-", total ≤ 254, and no whitespace, control
    /// characters or the separators `<>()[],;:"\`.
    static func isPlausibleAddress(_ address: String) -> Bool {
        guard address.count >= 3, address.count <= 254 else { return false }
        let forbidden = Set("<>()[],;:\"\\")
        for scalar in address.unicodeScalars {
            if scalar.properties.isWhitespace || InputValidation.isControl(scalar) { return false }
        }
        if address.contains(where: { forbidden.contains($0) }) { return false }
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0], domain = parts[1]
        guard !local.isEmpty, local.count <= 64, !domain.isEmpty, domain.contains(".") else { return false }
        guard let first = domain.first, let last = domain.last,
              first != ".", first != "-", last != ".", last != "-", !domain.contains("..") else { return false }
        return true
    }
}
