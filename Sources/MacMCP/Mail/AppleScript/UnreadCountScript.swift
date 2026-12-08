enum UnreadCountScript {
    enum Scope: Equatable {
        case mailbox(account: String, mailbox: String)
        case account(String)
        case allAccounts
    }

    static func count(_ scope: Scope) -> MailScript {
        switch scope {
        case .mailbox(let account, let mailbox):
            return MailScript(source: mailboxSource, arguments: [account, mailbox], timeout: MailTimeouts.short)
        case .account(let account):
            return MailScript(source: accountSource, arguments: [account], timeout: MailTimeouts.short)
        case .allAccounts:
            return MailScript(source: allAccountsSource, timeout: MailTimeouts.unreadAllAccounts)
        }
    }

    /// argv: 1 account, 2 mailbox. Output: {"unread": n}
    static let mailboxSource = MailScriptLibrary.compose(#"""
    on run argv
    	set acctName to item 1 of argv
    	set mbName to item 2 of argv
    	tell application "Mail"
    		set unreadTotal to unread count of mailbox mbName of account acctName
    	end tell
    	return "{\"unread\":" & my jsonScalar(unreadTotal) & "}"
    end run
    """#)

    /// argv: 1 account. Output: {"names": [...], "unread": [...]} for every mailbox of the account.
    static let accountSource = MailScriptLibrary.compose(#"""
    on run argv
    	set acctName to item 1 of argv
    	tell application "Mail"
    		set acctRef to account acctName
    		set boxNames to my asList(name of every mailbox of acctRef)
    		set boxUnread to my asList(unread count of every mailbox of acctRef)
    	end tell
    	return "{\"names\":" & my jsonStringList(boxNames) & ",\"unread\":" & my jsonScalarList(boxUnread) & "}"
    end run
    """#)

    /// No argv. Output: {"inbox": n|null, "accounts": [{"name": ..., "unread": n|null}]}
    /// `inbox` is the unread count of Mail's combined Inbox; per-account totals sum every mailbox.
    static let allAccountsSource = MailScriptLibrary.compose(#"""
    on run argv
    	set inboxUnread to missing value
    	set out to {}
    	tell application "Mail"
    		try
    			set inboxUnread to unread count of inbox
    		end try
    		set accountRefs to every account
    		repeat with accountItem in accountRefs
    			set acctRef to contents of accountItem
    			set acctLabel to missing value
    			set acctUnread to missing value
    			try
    				set acctLabel to name of acctRef
    			end try
    			try
    				set counts to my asList(unread count of every mailbox of acctRef)
    				set acctUnread to 0
    				repeat with c in counts
    					set acctUnread to acctUnread + (contents of c)
    				end repeat
    			end try
    			set end of out to {acctLabel, acctUnread}
    		end repeat
    	end tell
    	set jsonItems to {}
    	repeat with entry in out
    		set end of jsonItems to "{\"name\":" & my jsonString(item 1 of entry) & ",\"unread\":" & my jsonScalar(item 2 of entry) & "}"
    	end repeat
    	return "{\"inbox\":" & my jsonScalar(inboxUnread) & ",\"accounts\":[" & my joinList(jsonItems, ",") & "]}"
    end run
    """#)
}
