import Foundation

// Decodable shapes of the JSON the Mail scripts print. Every value that originates in Mail is
// optional: the scripts emit `null` for `missing value` or for a property that failed to read.

struct MailAccount: Decodable, Sendable, Equatable {
    let name: String?
    let enabled: Bool?
    let emailAddresses: [String?]
}

/// Parallel name / unread-count lists for the mailboxes of one account.
struct MailboxListPayload: Decodable, Sendable {
    let names: [String?]
    let unread: [Int?]

    struct Entry: Equatable {
        let name: String
        let unread: Int?
    }

    /// Zip the lists. Throws if their lengths differ (the bulk reads disagree).
    func zipped() throws -> [Entry] {
        guard names.count == unread.count || unread.isEmpty else { throw MailPayloadError.inconsistentLists }
        return names.enumerated().compactMap { index, name in
            guard let name else { return nil }
            return Entry(name: name, unread: index < unread.count ? unread[index] : nil)
        }
    }
}

struct MailUnreadMailboxPayload: Decodable, Sendable {
    let unread: Int?
}

struct MailUnreadAllPayload: Decodable, Sendable {
    struct Account: Decodable, Sendable {
        let name: String?
        let unread: Int?
    }
    let inbox: Int?
    let accounts: [Account]
}

/// One row of `mail_list_messages` / `mail_search_messages`.
struct MailMessageSummary: Equatable, Sendable {
    let id: Int
    let subject: String?
    let sender: String?
    /// Local wall-clock date from AppleScript («class isot»), e.g. `2026-03-15T14:00:00`.
    let dateReceived: String?
    let isRead: Bool?
    /// Mail `flag index` (-1 = not flagged), nil if it could not be read.
    let flagIndex: Int?
    /// Mail `flagged status`, used when `flagIndex` is unavailable.
    var isFlagged: Bool? = nil
    let preview: String?
    /// Set for search results (which can span accounts).
    var account: String? = nil
    var mailbox: String? = nil

    var flagLabel: String? { MailFlagColor.label(flagIndex: flagIndex, flagged: isFlagged) }
}

enum MailPayloadError: Error {
    case inconsistentLists
    case unstableMailbox
}

/// Output of `MessagesScript`: one list per property for the same range of messages.
struct MessageListPayload: Decodable, Sendable {
    let total: Int
    let start: Int
    let stable: Bool?
    let ids: [Int?]
    let subjects: [String?]
    let senders: [String?]
    let dates: [String?]
    let read: [Bool?]
    let flagged: [Bool?]
    let flagIndex: [Int?]
    let previews: [String?]

    /// Zip the property lists into rows.
    ///
    /// All property lists must have exactly as many entries as `ids` (the script substitutes a
    /// list of nulls when a bulk read fails); `previews` may be shorter (only the first few
    /// messages get one). Rows whose id is null are dropped. Throws `.unstableMailbox` if the
    /// script reported that the mailbox kept changing during the read.
    func zipped() throws -> [MailMessageSummary] {
        if stable == false { throw MailPayloadError.unstableMailbox }
        let n = ids.count
        guard subjects.count == n, senders.count == n, dates.count == n, read.count == n,
              flagged.count == n, flagIndex.count == n, previews.count <= n else {
            throw MailPayloadError.inconsistentLists
        }
        var rows: [MailMessageSummary] = []
        rows.reserveCapacity(n)
        for i in 0..<n {
            guard let id = ids[i] else { continue }
            rows.append(MailMessageSummary(
                id: id,
                subject: subjects[i],
                sender: senders[i],
                dateReceived: dates[i],
                isRead: read[i],
                flagIndex: flagIndex[i],
                isFlagged: flagged[i],
                preview: i < previews.count ? previews[i] : nil
            ))
        }
        return rows
    }
}

/// Output of `SearchScript`.
struct MailSearchPayload: Decodable, Sendable {
    struct Result: Decodable, Sendable {
        let id: Int?
        let account: String?
        let mailbox: String?
        let subject: String?
        let sender: String?
        let date: String?
        let read: Bool?
        let flagIndex: Int?
    }
    let total: Int
    let searched: Int
    let skippedMailboxes: Int
    let failed: [String?]
    let results: [Result]

    var summaries: [MailMessageSummary] {
        results.compactMap { r in
            guard let id = r.id else { return nil }
            var row = MailMessageSummary(
                id: id, subject: r.subject, sender: r.sender, dateReceived: r.date,
                isRead: r.read, flagIndex: r.flagIndex, preview: nil
            )
            row.account = r.account
            row.mailbox = r.mailbox
            return row
        }
    }
}

/// Output of `ReadMessageScript`.
struct MailMessageDetail: Decodable, Sendable {
    let id: Int?
    let subject: String?
    let sender: String?
    let replyTo: String?
    let dateReceived: String?
    let dateSent: String?
    let read: Bool?
    let flagged: Bool?
    let flagIndex: Int?
    let messageID: String?
    let toAddresses: [String?]
    let toNames: [String?]
    let ccAddresses: [String?]
    let ccNames: [String?]
    let attachmentNames: [String?]
    let attachmentSizes: [Int?]
    let bodyClipped: Bool?
    let body: String?

    struct Attachment: Equatable {
        let name: String?
        let size: Int?
    }

    var attachments: [Attachment] {
        attachmentNames.enumerated().map { index, name in
            Attachment(name: name, size: index < attachmentSizes.count ? attachmentSizes[index] : nil)
        }
    }

    /// "Name <address>" (or just the address) for each recipient; names are matched by position
    /// only when the name list has the same length as the address list.
    static func recipients(addresses: [String?], names: [String?]) -> [String] {
        let useNames = names.count == addresses.count
        return addresses.enumerated().compactMap { index, address in
            guard let address, !address.isEmpty else { return nil }
            if useNames, let name = names[index], !name.isEmpty, name != address {
                return "\(name) <\(address)>"
            }
            return address
        }
    }

    var to: [String] { Self.recipients(addresses: toAddresses, names: toNames) }
    var cc: [String] { Self.recipients(addresses: ccAddresses, names: ccNames) }

    var flagLabel: String? { MailFlagColor.label(flagIndex: flagIndex, flagged: flagged) }
}
