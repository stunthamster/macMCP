import MCP
import Foundation

/// Mail.app tools (AppleScript via osascript). Mail's Automation permission prompt appears on
/// the first script run, i.e. on the first tool call — never at startup.
///
/// All client- and Mail-supplied strings reach the scripts as argv (see `MailScript`); output is
/// built by `MailFormatter`, which routes Mail-originated text through `UntrustedContent`.
final class MailModule: ToolModule {
    let name = "mail"
    let tools: [Tool]
    private let runner: AppleScriptRunner
    private let rateLimiter: RateLimiter

    init(runner: AppleScriptRunner = AppleScriptRunner(timeoutSeconds: 30.0), rateLimiter: RateLimiter = RateLimiter()) {
        self.runner = runner
        self.rateLimiter = rateLimiter
        self.tools = MailToolRegistry.allTools()
    }

    func handle(name: String, arguments: [String: Value]?) async throws -> CallTool.Result? {
        guard let allowed = MailToolRegistry.allowedArguments[name] else { return nil }
        do {
            let args = try MailArguments(arguments, allowed: allowed)
            switch name {
            case "check_permissions": return try await checkPermissions()
            case "mail_list_accounts": return try await listAccounts()
            case "mail_list_mailboxes": return try await listMailboxes(args)
            case "mail_list_messages": return try await listMessages(args)
            case "mail_read_message": return try await readMessage(args)
            case "mail_search_messages": return try await searchMessages(args)
            case "mail_get_unread_count": return try await getUnreadCount(args)
            case "mail_set_flag": return try await setFlag(args)
            case "mail_mark_read": return try await markRead(args)
            case "mail_move_message": return try await moveMessage(args)
            case "mail_create_draft": return try await createDraft(args)
            default: return nil
            }
        } catch let error as MailInputError {
            return ToolResult.error("Validation error: \(error.description)")
        } catch let error as MailPayloadError {
            switch error {
            case .unstableMailbox:
                return ToolResult.error("Error: the mailbox changed while it was being read (new mail arrived). Please try again.")
            case .inconsistentLists:
                throw AppleScriptError.invalidOutput
            }
        }
    }

    // MARK: - Running scripts

    private func run(_ script: MailScript) async throws -> String {
        try await runner.run(script: script.source, arguments: script.arguments, timeout: script.timeout)
    }

    private func runJSON<T: Decodable & Sendable>(_ type: T.Type, _ script: MailScript) async throws -> T {
        try await runner.runJSON(type, script: script.source, arguments: script.arguments, timeout: script.timeout)
    }

    // MARK: - Read-only tools

    private func checkPermissions() async throws -> CallTool.Result {
        struct Status: Decodable { let accountCount: Int? }
        do {
            let status = try await runJSON(Status.self, PermissionsScript.checkMailAccess())
            return ToolResult.text("Mail.app access: OK (\(status.accountCount.map(String.init) ?? "unknown number of") account(s)).")
        } catch AppleScriptError.permissionDenied {
            return ToolResult.error("""
                Mail.app access: DENIED

                To fix this:
                1. Open System Settings > Privacy & Security > Automation
                2. Find the app running this server (e.g. Claude, or your terminal)
                3. Enable the toggle for "Mail"
                4. Restart that app if the change does not take effect

                If no toggle exists, call any mail tool once; macOS should then ask for permission.
                """)
        } catch AppleScriptError.mailNotRunning {
            return ToolResult.error("Mail.app is not running and could not be launched. Please open Mail and try again.")
        }
    }

    private func listAccounts() async throws -> CallTool.Result {
        let accounts = try await runJSON([MailAccount].self, AccountsScript.listAll())
        return ToolResult.text(MailFormatter.accounts(accounts))
    }

    private func listMailboxes(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.requiredString("account_name")
        let payload = try await runJSON(MailboxListPayload.self, MailboxesScript.list(accountName: account))
        return ToolResult.text(MailFormatter.mailboxes(account: account, try payload.zipped()))
    }

    private func listMessages(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.requiredString("account_name")
        let mailbox = try args.requiredString("mailbox_name")
        let limit = try args.int("limit", default: 25, range: 1...MessagesScript.maxLimit)
        let offset = try args.int("offset", default: 0, range: 0...1_000_000)
        let includePreview = try args.bool("include_preview", default: false)
        let previews = includePreview ? min(MessagesScript.maxPreviews, limit) : 0

        let script = MessagesScript.list(accountName: account, mailboxName: mailbox, offset: offset, limit: limit, previews: previews)
        let payload = try await runJSON(MessageListPayload.self, script)
        let messages = try payload.zipped()
        return ToolResult.text(MailFormatter.messageList(
            account: account, mailbox: mailbox, total: payload.total, offset: offset,
            messages: messages, previewsRequested: includePreview, previewCount: min(previews, messages.count)
        ))
    }

    private func readMessage(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.requiredString("account_name")
        let mailbox = try args.requiredString("mailbox_name")
        let messageID = try args.requiredInt("message_id", range: MailMessageIDRange.range)
        let bodyOffset = try args.int("body_offset", default: 0, range: 0...ReadMessageScript.maxSourceChars)
        let maxLength = try args.int("max_length", default: MailText.defaultPageLength, range: 500...MailText.maxPageLength)

        let script = ReadMessageScript.read(accountName: account, mailboxName: mailbox, messageID: messageID)
        let detail = try await runJSON(MailMessageDetail.self, script)
        return ToolResult.text(MailFormatter.messageDetail(
            detail, account: account, mailbox: mailbox, requestedID: messageID,
            bodyOffset: bodyOffset, maxLength: maxLength
        ))
    }

    private func searchMessages(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.optionalString("account_name")
        let mailbox = try args.optionalString("mailbox_name")
        let subject = try args.optionalString("subject_contains", maxLength: MailArguments.maxQueryLength)
        let sender = try args.optionalString("sender_contains", maxLength: MailArguments.maxQueryLength)
        let unread = try args.optionalBool("is_unread")
        let after = try args.optionalDate("received_after")
        let before = try args.optionalDate("received_before")
        let limit = try args.int("limit", default: 20, range: 1...SearchScript.maxLimit)
        let offset = try args.int("offset", default: 0, range: 0...SearchScript.maxOffset)

        if mailbox != nil && account == nil {
            throw MailInputError.invalid(parameter: "mailbox_name", reason: "requires account_name")
        }
        if let after, let before, after.date >= before.date {
            throw MailInputError.invalid(parameter: "received_before", reason: "must be later than received_after")
        }

        let criteria = SearchScript.Criteria(
            subjectContains: subject,
            senderContains: sender,
            read: unread.map { $0 ? .unreadOnly : .readOnly },
            receivedAfter: after.map { SearchScript.LocalDateParts($0.date) },
            receivedBefore: before.map { SearchScript.LocalDateParts($0.date) }
        )
        if criteria.isEmpty {
            throw MailInputError.invalid(
                parameter: "subject_contains",
                reason: "is missing: give at least one of subject_contains, sender_contains, is_unread, received_after or received_before"
            )
        }

        let scope: SearchScript.Scope
        let scopeLabel: String
        if let account, let mailbox {
            scope = .mailbox(account: account, mailbox: mailbox)
            scopeLabel = "in \(UntrustedContent.inline(account, maxLength: MailFormatter.nameMax)) / \(UntrustedContent.inline(mailbox, maxLength: MailFormatter.nameMax))"
        } else if let account {
            scope = .accountInbox(account: account)
            scopeLabel = "in the inbox of \(UntrustedContent.inline(account, maxLength: MailFormatter.nameMax))"
        } else {
            scope = .allInboxes
            scopeLabel = "in the inboxes of all accounts"
        }

        let payload = try await runJSON(MailSearchPayload.self, SearchScript.search(scope: scope, criteria: criteria, offset: offset, limit: limit))
        let description = MailFormatter.SearchDescription(
            scope: scopeLabel,
            filters: Self.filterDescriptions(subject: subject, sender: sender, unread: unread, after: after, before: before)
        )
        return ToolResult.text(MailFormatter.searchResults(payload, description: description, offset: offset, limit: limit))
    }

    static func filterDescriptions(subject: String?, sender: String?, unread: Bool?, after: ParsedDate?, before: ParsedDate?) -> [String] {
        var filters: [String] = []
        if let subject { filters.append("subject containing \"\(UntrustedContent.inline(subject, maxLength: 100))\"") }
        if let sender { filters.append("sender containing \"\(UntrustedContent.inline(sender, maxLength: 100))\"") }
        if let unread { filters.append(unread ? "unread" : "read") }
        if let after { filters.append("received at/after \(DateFormatting.dateTime(after.date))") }
        if let before { filters.append("received before \(DateFormatting.dateTime(before.date))") }
        return filters
    }

    private func getUnreadCount(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.optionalString("account_name")
        let mailbox = try args.optionalString("mailbox_name")
        switch (account, mailbox) {
        case (let account?, let mailbox?):
            let payload = try await runJSON(MailUnreadMailboxPayload.self, UnreadCountScript.count(.mailbox(account: account, mailbox: mailbox)))
            return ToolResult.text(MailFormatter.unreadMailbox(account: account, mailbox: mailbox, unread: payload.unread))
        case (let account?, nil):
            let payload = try await runJSON(MailboxListPayload.self, UnreadCountScript.count(.account(account)))
            return ToolResult.text(MailFormatter.unreadAccount(account: account, try payload.zipped()))
        case (nil, _?):
            throw MailInputError.invalid(parameter: "mailbox_name", reason: "requires account_name")
        case (nil, nil):
            let payload = try await runJSON(MailUnreadAllPayload.self, UnreadCountScript.count(.allAccounts))
            return ToolResult.text(MailFormatter.unreadAll(payload))
        }
    }

    // MARK: - Mutating tools

    private func setFlag(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.requiredString("account_name")
        let mailbox = try args.requiredString("mailbox_name")
        let messageID = try args.requiredInt("message_id", range: MailMessageIDRange.range)
        let color = try args.requiredEnum("color", MailFlagColor.self)

        try await rateLimiter.checkWrite()
        _ = try await run(FlagScript.setFlag(accountName: account, mailboxName: mailbox, messageID: messageID, color: color))
        await rateLimiter.recordWrite()
        AuditLog.record("mail_set_flag", ids: ["message": String(messageID)], attributes: ["color": .token(color.rawValue)])

        return ToolResult.text(color == .none
            ? "Flag removed from message \(messageID)."
            : "Message \(messageID) flagged \(color.rawValue).")
    }

    private func markRead(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.requiredString("account_name")
        let mailbox = try args.requiredString("mailbox_name")
        let messageID = try args.requiredInt("message_id", range: MailMessageIDRange.range)
        let read = try args.requiredBool("read")

        try await rateLimiter.checkWrite()
        _ = try await run(ReadStatusScript.setRead(accountName: account, mailboxName: mailbox, messageID: messageID, read: read))
        await rateLimiter.recordWrite()
        AuditLog.record("mail_mark_read", ids: ["message": String(messageID)], attributes: ["read": .bool(read)])

        return ToolResult.text("Message \(messageID) marked \(read ? "read" : "unread").")
    }

    private func moveMessage(_ args: MailArguments) async throws -> CallTool.Result {
        let account = try args.requiredString("account_name")
        let source = try args.requiredString("mailbox_name")
        let messageID = try args.requiredInt("message_id", range: MailMessageIDRange.range)
        let destination = try args.requiredString("destination_mailbox")

        if source == destination {
            throw MailInputError.invalid(parameter: "destination_mailbox", reason: "is the mailbox the message is already in")
        }
        if MoveMessageScript.isBlockedName(destination) {
            return ToolResult.error(Self.blockedDestinationMessage)
        }
        if MoveMessageScript.isOutboxName(source) {
            return ToolResult.error(Self.blockedSourceMessage)
        }

        try await rateLimiter.checkWrite()
        struct Status: Decodable { let status: String }
        let script = MoveMessageScript.move(accountName: account, fromMailbox: source, messageID: messageID, toMailbox: destination)
        let result = try await runJSON(Status.self, script)
        switch result.status {
        case "moved":
            await rateLimiter.recordWrite()
            AuditLog.record("mail_move_message", ids: ["message": String(messageID)], attributes: ["result": .token("moved")])
            return ToolResult.text("Moved message \(messageID) to '\(UntrustedContent.inline(destination, maxLength: MailFormatter.nameMax))'. It has a new id there; use mail_list_messages or mail_search_messages on that mailbox to find it.")
        case "blocked_destination":
            AuditLog.record("mail_move_message", ids: ["message": String(messageID)], attributes: ["result": .token("blocked")])
            return ToolResult.error(Self.blockedDestinationMessage)
        case "blocked_source":
            AuditLog.record("mail_move_message", ids: ["message": String(messageID)], attributes: ["result": .token("blocked")])
            return ToolResult.error(Self.blockedSourceMessage)
        default:
            throw AppleScriptError.invalidOutput
        }
    }

    static let blockedDestinationMessage = "Refused: mail_move_message does not move messages to Trash, Junk, Drafts or Outbox (that would delete, report or send mail). Ask the user to do this in Mail if they want it."
    static let blockedSourceMessage = "Refused: messages in the Outbox are being sent and are not moved by this tool."

    private func createDraft(_ args: MailArguments) async throws -> CallTool.Result {
        let draft = try MailDraftRequest(args)
        try await rateLimiter.checkCreate()
        _ = try await run(DraftScript.create(subject: draft.subject, body: draft.body, to: draft.to, cc: draft.cc, showWindow: draft.openWindow))
        await rateLimiter.recordCreate()
        AuditLog.record(
            "mail_create_draft",
            attributes: ["to_count": .int(draft.to.count), "cc_count": .int(draft.cc.count), "window": .bool(draft.openWindow)]
        )
        var text = "Draft saved to Mail's Drafts mailbox (not sent)"
        let recipients = draft.to.count + draft.cc.count
        text += recipients > 0 ? " with \(recipients) recipient(s)." : " without recipients."
        text += draft.openWindow ? " It is also open in a compose window." : " The user can open it from Drafts to review and send it."
        return ToolResult.text(text)
    }
}

/// Validated arguments of `mail_create_draft`.
struct MailDraftRequest: Equatable {
    let to: [String]
    let cc: [String]
    let subject: String
    let body: String
    let openWindow: Bool

    init(to: [String], cc: [String], subject: String, body: String, openWindow: Bool) {
        self.to = to
        self.cc = cc
        self.subject = subject
        self.body = body
        self.openWindow = openWindow
    }

    init(_ args: MailArguments) throws {
        let to = try args.stringArray("to", maxCount: MailDraftLimits.maxRecipients, maxLength: 254)
        let cc = try args.stringArray("cc", maxCount: MailDraftLimits.maxRecipients, maxLength: 254)
        for (key, list) in [("to", to), ("cc", cc)] {
            for (index, address) in list.enumerated() where !MailText.isPlausibleAddress(address) {
                throw MailInputError.invalid(parameter: key, reason: "entry \(index + 1) is not a plain email address like name@example.com")
            }
        }
        let subject = try args.optionalString("subject", maxLength: MailDraftLimits.maxSubject) ?? ""
        let rawBody = try args.optionalText("body", maxLength: MailDraftLimits.maxBody) ?? ""
        let body = rawBody.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if to.isEmpty && cc.isEmpty && subject.isEmpty && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MailInputError.invalid(parameter: "to", reason: "is missing: give at least a recipient, a subject or a body")
        }
        self.init(to: to, cc: cc, subject: subject, body: body, openWindow: try args.bool("open_window", default: false))
    }
}
