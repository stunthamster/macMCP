/// A ready-to-run Mail AppleScript: fixed source plus the values it receives as `argv`.
///
/// Every value that comes from the client or from Mail travels in `arguments` and is read in the
/// script's `on run argv` handler. `source` is assembled only from constant fragments chosen in
/// Swift, so no user-controlled text is ever compiled as AppleScript.
struct MailScript: Sendable, Equatable {
    let source: String
    let arguments: [String]
    /// Per-call timeout passed to `AppleScriptRunner`; nil uses the runner default.
    let timeout: Double?

    init(source: String, arguments: [String] = [], timeout: Double? = nil) {
        self.source = source
        self.arguments = arguments
        self.timeout = timeout
    }
}

/// Per-script time limits (seconds). Mail can be slow on large mailboxes and IMAP accounts.
enum MailTimeouts {
    static let short: Double = 30
    static let list: Double = 60
    static let listWithPreviews: Double = 90
    static let read: Double = 60
    static let search: Double = 120
    static let unreadAllAccounts: Double = 60
    static let mutate: Double = 45
}

/// AppleScript handlers shared by the Mail scripts (JSON encoding, list helpers, date building).
///
/// Unlike `AppleScriptHelpers.escapeForJSON`, `jsonString` maps `missing value` to `null`,
/// coerces rich text to plain text, and turns CRLF into a single `\n` (AppleScript treats CR and
/// LF as separate characters, so replacing CR and LF independently doubled every CRLF newline).
/// Any other control characters are escaped later by `AppleScriptRunner.sanitizeJSON`.
enum MailScriptLibrary {
    static let handlers = #"""
    on replaceText(sourceText, searchText, replacementText)
    	set savedDelimiters to AppleScript's text item delimiters
    	set AppleScript's text item delimiters to searchText
    	set textItems to text items of sourceText
    	set AppleScript's text item delimiters to replacementText
    	set sourceText to textItems as text
    	set AppleScript's text item delimiters to savedDelimiters
    	return sourceText
    end replaceText

    on joinList(theList, separator)
    	set savedDelimiters to AppleScript's text item delimiters
    	set AppleScript's text item delimiters to separator
    	set joined to theList as text
    	set AppleScript's text item delimiters to savedDelimiters
    	return joined
    end joinList

    on asList(theValue)
    	if class of theValue is list then return theValue
    	return {theValue}
    end asList

    on blanks(n)
    	set out to {}
    	repeat n times
    		set end of out to missing value
    	end repeat
    	return out
    end blanks

    on jsonString(theValue)
    	if theValue is missing value then return "null"
    	try
    		set t to theValue as text
    	on error
    		return "null"
    	end try
    	set t to my replaceText(t, "\\", "\\\\")
    	set t to my replaceText(t, "\"", "\\\"")
    	set t to my replaceText(t, return & linefeed, "\\n")
    	set t to my replaceText(t, return, "\\n")
    	set t to my replaceText(t, linefeed, "\\n")
    	set t to my replaceText(t, tab, "\\t")
    	return "\"" & t & "\""
    end jsonString

    on jsonScalar(theValue)
    	if theValue is missing value then return "null"
    	try
    		set c to class of theValue
    		if c is boolean then
    			if theValue then return "true"
    			return "false"
    		end if
    		if c is integer then return theValue as text
    	end try
    	return "null"
    end jsonScalar

    on jsonDate(theValue)
    	if theValue is missing value then return "null"
    	try
    		return "\"" & ((theValue as «class isot») as string) & "\""
    	on error
    		return "null"
    	end try
    end jsonDate

    on jsonStringList(theList)
    	set out to {}
    	repeat with v in theList
    		set end of out to my jsonString(contents of v)
    	end repeat
    	return "[" & my joinList(out, ",") & "]"
    end jsonStringList

    on jsonScalarList(theList)
    	set out to {}
    	repeat with v in theList
    		set end of out to my jsonScalar(contents of v)
    	end repeat
    	return "[" & my joinList(out, ",") & "]"
    end jsonScalarList

    on jsonDateList(theList)
    	set out to {}
    	repeat with v in theList
    		set end of out to my jsonDate(contents of v)
    	end repeat
    	return "[" & my joinList(out, ",") & "]"
    end jsonDateList

    -- Build a local date from {year, month, day, seconds-of-day} given as text; "" year = none.
    -- Must be called outside any tell block (current date is a scripting addition).
    on makeDate(parts)
    	if (item 1 of parts) is "" then return missing value
    	set d to current date
    	set day of d to 1
    	set year of d to (item 1 of parts) as integer
    	set month of d to (item 2 of parts) as integer
    	set day of d to (item 3 of parts) as integer
    	set time of d to (item 4 of parts) as integer
    	return d
    end makeDate
    """#

    /// `handlers` followed by `body` (which must contain the `on run argv` handler).
    static func compose(_ body: String) -> String {
        handlers + "\n\n" + body
    }
}
