enum PermissionsScript {
    static func checkMailAccess() -> MailScript {
        MailScript(source: source, timeout: MailTimeouts.short)
    }

    static let source = #"""
    on run argv
    	tell application "Mail"
    		set acctCount to count of accounts
    	end tell
    	return "{\"status\":\"ok\",\"accountCount\":" & acctCount & "}"
    end run
    """#
}
