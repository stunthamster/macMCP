enum AccountsScript {
    /// Accounts with name, enabled flag and email addresses. Each property is read inside `try`
    /// so one misconfigured account cannot fail the whole listing.
    static func listAll() -> MailScript {
        MailScript(source: source, timeout: MailTimeouts.short)
    }

    static let source = MailScriptLibrary.compose(#"""
    on run argv
    	set out to {}
    	tell application "Mail"
    		set accountRefs to every account
    		repeat with accountItem in accountRefs
    			set acctRef to contents of accountItem
    			set acctLabel to missing value
    			set acctEnabled to missing value
    			set acctEmails to {}
    			try
    				set acctLabel to name of acctRef
    			end try
    			try
    				set acctEnabled to enabled of acctRef
    			end try
    			try
    				set acctEmails to my asList(email addresses of acctRef)
    			end try
    			set end of out to {acctLabel, acctEnabled, acctEmails}
    		end repeat
    	end tell
    	set jsonItems to {}
    	repeat with entry in out
    		set end of jsonItems to "{\"name\":" & my jsonString(item 1 of entry) & ",\"enabled\":" & my jsonScalar(item 2 of entry) & ",\"emailAddresses\":" & my jsonStringList(item 3 of entry) & "}"
    	end repeat
    	return "[" & my joinList(jsonItems, ",") & "]"
    end run
    """#)
}
