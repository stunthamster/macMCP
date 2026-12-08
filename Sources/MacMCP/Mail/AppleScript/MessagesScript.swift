enum MessagesScript {
    /// Largest page `mail_list_messages` accepts.
    static let maxLimit = 100
    /// At most this many messages per call get a body preview (each needs its full body loaded).
    static let maxPreviews = 10
    /// Characters of body text fetched per preview.
    static let previewChars = 200

    /// List a page of a mailbox.
    ///
    /// argv: 1 account, 2 mailbox, 3 first index (1-based), 4 count wanted, 5 number of previews,
    /// 6 preview length.
    ///
    /// Each property is fetched for the whole range in one Apple event
    /// (`subject of messages a thru b of mb`) and the parallel lists are zipped in Swift
    /// (`MessageListPayload.zipped()`). The id list is read before and after the property reads;
    /// if it changed (new mail shifted the indexes) the reads are retried, and after three tries
    /// the payload is marked `unstable`.
    static func list(accountName: String, mailboxName: String, offset: Int, limit: Int, previews: Int) -> MailScript {
        let previewCount = max(0, min(previews, maxPreviews, limit))
        return MailScript(
            source: source,
            arguments: [
                accountName,
                mailboxName,
                String(offset + 1),
                String(limit),
                String(previewCount),
                String(previewChars),
            ],
            timeout: previewCount > 0 ? MailTimeouts.listWithPreviews : MailTimeouts.list
        )
    }

    static let source = MailScriptLibrary.compose(#"""
    on run argv
    	set acctName to item 1 of argv
    	set mbName to item 2 of argv
    	set startIdx to (item 3 of argv) as integer
    	set wantedCount to (item 4 of argv) as integer
    	set previewCount to (item 5 of argv) as integer
    	set previewChars to (item 6 of argv) as integer

    	set msgIDs to {}
    	set subjectList to {}
    	set senderList to {}
    	set dateList to {}
    	set readList to {}
    	set flaggedList to {}
    	set flagIndexList to {}
    	set previewList to {}
    	set isStable to true

    	tell application "Mail"
    		set mb to mailbox mbName of account acctName
    		set totalCount to count of messages of mb
    		set endIdx to startIdx + wantedCount - 1
    		if endIdx > totalCount then set endIdx to totalCount
    		if startIdx <= endIdx then
    			set attempt to 0
    			repeat
    				set attempt to attempt + 1
    				set msgIDs to my asList(id of messages startIdx thru endIdx of mb)
    				set n to count of msgIDs
    				try
    					set subjectList to my asList(subject of messages startIdx thru endIdx of mb)
    				on error
    					set subjectList to my blanks(n)
    				end try
    				try
    					set senderList to my asList(sender of messages startIdx thru endIdx of mb)
    				on error
    					set senderList to my blanks(n)
    				end try
    				try
    					set dateList to my asList(date received of messages startIdx thru endIdx of mb)
    				on error
    					set dateList to my blanks(n)
    				end try
    				try
    					set readList to my asList(read status of messages startIdx thru endIdx of mb)
    				on error
    					set readList to my blanks(n)
    				end try
    				try
    					set flaggedList to my asList(flagged status of messages startIdx thru endIdx of mb)
    				on error
    					set flaggedList to my blanks(n)
    				end try
    				try
    					set flagIndexList to my asList(flag index of messages startIdx thru endIdx of mb)
    				on error
    					set flagIndexList to my blanks(n)
    				end try
    				set idsAfter to my asList(id of messages startIdx thru endIdx of mb)
    				if idsAfter = msgIDs then exit repeat
    				if attempt >= 3 then
    					set isStable to false
    					exit repeat
    				end if
    			end repeat

    			set previewEnd to startIdx + previewCount - 1
    			if previewEnd > endIdx then set previewEnd to endIdx
    			repeat with i from startIdx to previewEnd
    				set previewText to missing value
    				try
    					set msgRef to message i of mb
    					if (id of msgRef) = (item (i - startIdx + 1) of msgIDs) then
    						set bodyText to (content of msgRef) as text
    						if (count of bodyText) > previewChars then set bodyText to text 1 thru previewChars of bodyText
    						set previewText to bodyText
    					end if
    				end try
    				set end of previewList to previewText
    			end repeat
    		end if
    	end tell

    	set json to "{\"total\":" & totalCount & ",\"start\":" & startIdx & ",\"stable\":" & my jsonScalar(isStable)
    	set json to json & ",\"ids\":" & my jsonScalarList(msgIDs)
    	set json to json & ",\"subjects\":" & my jsonStringList(subjectList)
    	set json to json & ",\"senders\":" & my jsonStringList(senderList)
    	set json to json & ",\"dates\":" & my jsonDateList(dateList)
    	set json to json & ",\"read\":" & my jsonScalarList(readList)
    	set json to json & ",\"flagged\":" & my jsonScalarList(flaggedList)
    	set json to json & ",\"flagIndex\":" & my jsonScalarList(flagIndexList)
    	set json to json & ",\"previews\":" & my jsonStringList(previewList) & "}"
    	return json
    end run
    """#)
}
