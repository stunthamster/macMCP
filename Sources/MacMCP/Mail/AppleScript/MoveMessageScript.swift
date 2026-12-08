import Foundation

enum MoveMessageScript {
    /// Mailbox names refused as a destination (compared case-insensitively against the whole name
    /// and its last path component). Moving to Trash or Junk is a deletion or spam report in
    /// effect; Outbox and Drafts are part of Mail's sending pipeline. The script additionally
    /// compares against the account's real Trash/Junk/Outbox/Drafts mailboxes, so localized or
    /// renamed system mailboxes are caught too.
    static let blockedDestinationNames: Set<String> = [
        "trash", "deleted messages", "deleted items", "bin", "deleted",
        "junk", "junk e-mail", "junk email", "spam", "bulk mail",
        "outbox", "drafts",
    ]

    /// True when `name` looks like a Trash/Junk/Outbox/Drafts mailbox.
    static func isBlockedName(_ name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespaces).lowercased()
        let last = normalized.split(separator: "/").last.map(String.init) ?? normalized
        return blockedDestinationNames.contains(normalized)
            || blockedDestinationNames.contains(last.trimmingCharacters(in: .whitespaces))
    }

    /// True when `name` (or its last path component) is "Outbox".
    static func isOutboxName(_ name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespaces).lowercased()
        let last = normalized.split(separator: "/").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? normalized
        return normalized == "outbox" || last == "outbox"
    }

    /// Move one message to another mailbox of the same account.
    /// argv: 1 account, 2 source mailbox, 3 message id, 4 destination mailbox.
    /// Output: {"status": "moved" | "blocked_destination" | "blocked_source"}
    static func move(accountName: String, fromMailbox: String, messageID: Int, toMailbox: String) -> MailScript {
        MailScript(
            source: source,
            arguments: [accountName, fromMailbox, String(messageID), toMailbox],
            timeout: MailTimeouts.mutate
        )
    }

    static let source = #"""
    on run argv
    	set acctName to item 1 of argv
    	set srcName to item 2 of argv
    	set wantedID to (item 3 of argv) as integer
    	set destName to item 4 of argv
    	tell application "Mail"
    		set acctRef to account acctName
    		set srcBox to mailbox srcName of acctRef
    		set destBox to mailbox destName of acctRef
    		set destBlocked to false
    		set srcBlocked to false
    		-- Refuse the account's Trash, Junk, Outbox and Drafts mailboxes as destination, and
    		-- refuse taking messages out of the Outbox.
    		set specialTops to {}
    		try
    			set end of specialTops to {trash mailbox, false}
    		end try
    		try
    			set end of specialTops to {junk mailbox, false}
    		end try
    		try
    			set end of specialTops to {outbox, true}
    		end try
    		try
    			set end of specialTops to {drafts mailbox, false}
    		end try
    		repeat with specialItem in specialTops
    			set topRef to item 1 of specialItem
    			set guardSource to item 2 of specialItem
    			try
    				repeat with childItem in (every mailbox of topRef)
    					set childRef to contents of childItem
    					try
    						if (name of account of childRef) is acctName then
    							set childLabel to name of childRef
    							if childLabel is destName then set destBlocked to true
    							if guardSource and childLabel is srcName then set srcBlocked to true
    						end if
    					end try
    				end repeat
    			end try
    		end repeat
    		if destBlocked then return "{\"status\":\"blocked_destination\"}"
    		if srcBlocked then return "{\"status\":\"blocked_source\"}"
    		set msgRef to first message of srcBox whose id is wantedID
    		move msgRef to destBox
    	end tell
    	return "{\"status\":\"moved\"}"
    end run
    """#
}
