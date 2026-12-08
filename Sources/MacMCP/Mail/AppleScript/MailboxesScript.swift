enum MailboxesScript {
    /// Names and unread counts of every mailbox of one account, fetched as two bulk events.
    /// argv: 1 account name.
    static func list(accountName: String) -> MailScript {
        MailScript(source: source, arguments: [accountName], timeout: MailTimeouts.short)
    }

    static let source = MailScriptLibrary.compose(#"""
    on run argv
    	set acctName to item 1 of argv
    	tell application "Mail"
    		set acctRef to account acctName
    		set boxNames to my asList(name of every mailbox of acctRef)
    		try
    			set boxUnread to my asList(unread count of every mailbox of acctRef)
    		on error
    			set boxUnread to my blanks(count of boxNames)
    		end try
    	end tell
    	return "{\"names\":" & my jsonStringList(boxNames) & ",\"unread\":" & my jsonScalarList(boxUnread) & "}"
    end run
    """#)
}
