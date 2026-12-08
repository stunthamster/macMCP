enum ReadMessageScript {
    /// Bodies longer than this (in AppleScript characters) are clipped inside the script so one
    /// enormous message cannot blow the runner's output limit. Paging happens in Swift.
    static let maxSourceChars = 400_000

    /// Read one message. argv: 1 account, 2 mailbox, 3 message id, 4 max body characters.
    ///
    /// Every optional property is read inside `try`, so a message with an odd header, missing
    /// recipients or undownloaded attachments still returns everything else.
    static func read(accountName: String, mailboxName: String, messageID: Int) -> MailScript {
        MailScript(
            source: source,
            arguments: [accountName, mailboxName, String(messageID), String(maxSourceChars)],
            timeout: MailTimeouts.read
        )
    }

    static let source = MailScriptLibrary.compose(#"""
    on run argv
    	set acctName to item 1 of argv
    	set mbName to item 2 of argv
    	set wantedID to (item 3 of argv) as integer
    	set maxChars to (item 4 of argv) as integer

    	set vSubject to missing value
    	set vSender to missing value
    	set vReplyTo to missing value
    	set vReceived to missing value
    	set vSent to missing value
    	set vRead to missing value
    	set vFlagged to missing value
    	set vFlagIndex to missing value
    	set vHeaderID to missing value
    	set toAddrs to {}
    	set toNames to {}
    	set ccAddrs to {}
    	set ccNames to {}
    	set attNames to {}
    	set attSizes to {}
    	set vBody to missing value
    	set bodyClipped to false

    	tell application "Mail"
    		set mb to mailbox mbName of account acctName
    		set msgRef to first message of mb whose id is wantedID
    		set vID to id of msgRef
    		try
    			set vSubject to subject of msgRef
    		end try
    		try
    			set vSender to sender of msgRef
    		end try
    		try
    			set vReplyTo to reply to of msgRef
    		end try
    		try
    			set vReceived to date received of msgRef
    		end try
    		try
    			set vSent to date sent of msgRef
    		end try
    		try
    			set vRead to read status of msgRef
    		end try
    		try
    			set vFlagged to flagged status of msgRef
    		end try
    		try
    			set vFlagIndex to flag index of msgRef
    		end try
    		try
    			set vHeaderID to message id of msgRef
    		end try
    		try
    			set toAddrs to my asList(address of every to recipient of msgRef)
    			try
    				set toNames to my asList(name of every to recipient of msgRef)
    			end try
    		end try
    		try
    			set ccAddrs to my asList(address of every cc recipient of msgRef)
    			try
    				set ccNames to my asList(name of every cc recipient of msgRef)
    			end try
    		end try
    		try
    			set attNames to my asList(name of every mail attachment of msgRef)
    			try
    				set attSizes to my asList(file size of every mail attachment of msgRef)
    			end try
    		end try
    		try
    			set vBody to (content of msgRef) as text
    		end try
    	end tell

    	if vBody is not missing value then
    		if (count of vBody) > maxChars then
    			set vBody to text 1 thru maxChars of vBody
    			set bodyClipped to true
    		end if
    	end if

    	set json to "{\"id\":" & my jsonScalar(vID)
    	set json to json & ",\"subject\":" & my jsonString(vSubject)
    	set json to json & ",\"sender\":" & my jsonString(vSender)
    	set json to json & ",\"replyTo\":" & my jsonString(vReplyTo)
    	set json to json & ",\"dateReceived\":" & my jsonDate(vReceived)
    	set json to json & ",\"dateSent\":" & my jsonDate(vSent)
    	set json to json & ",\"read\":" & my jsonScalar(vRead)
    	set json to json & ",\"flagged\":" & my jsonScalar(vFlagged)
    	set json to json & ",\"flagIndex\":" & my jsonScalar(vFlagIndex)
    	set json to json & ",\"messageID\":" & my jsonString(vHeaderID)
    	set json to json & ",\"toAddresses\":" & my jsonStringList(toAddrs)
    	set json to json & ",\"toNames\":" & my jsonStringList(toNames)
    	set json to json & ",\"ccAddresses\":" & my jsonStringList(ccAddrs)
    	set json to json & ",\"ccNames\":" & my jsonStringList(ccNames)
    	set json to json & ",\"attachmentNames\":" & my jsonStringList(attNames)
    	set json to json & ",\"attachmentSizes\":" & my jsonScalarList(attSizes)
    	set json to json & ",\"bodyClipped\":" & my jsonScalar(bodyClipped)
    	set json to json & ",\"body\":" & my jsonString(vBody) & "}"
    	return json
    end run
    """#)
}
