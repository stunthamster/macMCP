/// Mail's flag colours, in `flag index` order (0 = red … 6 = gray; -1 = not flagged).
enum MailFlagColor: String, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, purple, gray, none

    var flagIndex: Int {
        switch self {
        case .red: return 0
        case .orange: return 1
        case .yellow: return 2
        case .green: return 3
        case .blue: return 4
        case .purple: return 5
        case .gray: return 6
        case .none: return -1
        }
    }

    /// The colour for a Mail `flag index`; nil for values outside -1...6.
    init?(flagIndex: Int) {
        guard let match = Self.allCases.first(where: { $0.flagIndex == flagIndex }) else { return nil }
        self = match
    }

    static var allNames: [String] { allCases.map(\.rawValue) }

    /// Display label for a message's flag: the colour name, "flagged" when only `flagged status`
    /// is known (or the index is outside Mail's range), or nil when not flagged / unknown.
    static func label(flagIndex: Int?, flagged: Bool?) -> String? {
        if let flagIndex {
            if flagIndex < 0 { return nil }
            return MailFlagColor(flagIndex: flagIndex)?.rawValue ?? "flagged"
        }
        return flagged == true ? "flagged" : nil
    }
}

enum FlagScript {
    /// Set (`flag index` 0…6) or clear (`flagged status` false) the flag of one message.
    /// argv: 1 account, 2 mailbox, 3 message id, 4 flag index (-1 clears).
    static func setFlag(accountName: String, mailboxName: String, messageID: Int, color: MailFlagColor) -> MailScript {
        MailScript(
            source: source,
            arguments: [accountName, mailboxName, String(messageID), String(color.flagIndex)],
            timeout: MailTimeouts.mutate
        )
    }

    static let source = #"""
    on run argv
    	set acctName to item 1 of argv
    	set mbName to item 2 of argv
    	set wantedID to (item 3 of argv) as integer
    	set newIndex to (item 4 of argv) as integer
    	tell application "Mail"
    		set msgRef to first message of (mailbox mbName of account acctName) whose id is wantedID
    		if newIndex < 0 then
    			set flagged status of msgRef to false
    		else
    			set flag index of msgRef to newIndex
    		end if
    	end tell
    	return "ok"
    end run
    """#
}

enum ReadStatusScript {
    /// Mark one message read or unread. argv: 1 account, 2 mailbox, 3 message id, 4 "true"/"false".
    static func setRead(accountName: String, mailboxName: String, messageID: Int, read: Bool) -> MailScript {
        MailScript(
            source: source,
            arguments: [accountName, mailboxName, String(messageID), read ? "true" : "false"],
            timeout: MailTimeouts.mutate
        )
    }

    static let source = #"""
    on run argv
    	set acctName to item 1 of argv
    	set mbName to item 2 of argv
    	set wantedID to (item 3 of argv) as integer
    	set markRead to ((item 4 of argv) is "true")
    	tell application "Mail"
    		set msgRef to first message of (mailbox mbName of account acctName) whose id is wantedID
    		set read status of msgRef to markRead
    	end tell
    	return "ok"
    end run
    """#
}
