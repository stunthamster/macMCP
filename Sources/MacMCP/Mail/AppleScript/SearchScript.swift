import Foundation

enum SearchScript {
    static let maxLimit = 50
    static let maxOffset = 5_000
    /// Most mailboxes searched when no account is given (one inbox per account).
    static let maxMailboxes = 25

    enum Scope: Equatable {
        /// One named mailbox of one account.
        case mailbox(account: String, mailbox: String)
        /// The inbox of one account.
        case accountInbox(account: String)
        /// The inbox of every account (up to `maxMailboxes`).
        case allInboxes

        var mode: String {
            switch self {
            case .mailbox: return "mailbox"
            case .accountInbox: return "account_inbox"
            case .allInboxes: return "all_inboxes"
            }
        }
    }

    enum ReadFilter: Equatable {
        case unreadOnly
        case readOnly
    }

    /// Local wall-clock components passed to the script's `makeDate` handler.
    struct LocalDateParts: Equatable {
        let year: Int
        let month: Int
        let day: Int
        let secondsOfDay: Int

        init(year: Int, month: Int, day: Int, secondsOfDay: Int) {
            self.year = year
            self.month = month
            self.day = day
            self.secondsOfDay = secondsOfDay
        }

        /// Components of `date` in `timeZone` (AppleScript dates are local wall-clock values).
        init(_ date: Date, timeZone: TimeZone = .current) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            self.init(
                year: c.year ?? 1970,
                month: c.month ?? 1,
                day: c.day ?? 1,
                secondsOfDay: (c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0)
            )
        }

        var arguments: [String] { [String(year), String(month), String(day), String(secondsOfDay)] }
        static let none = ["", "", "", ""]
    }

    struct Criteria: Equatable {
        var subjectContains: String?
        var senderContains: String?
        var read: ReadFilter?
        var receivedAfter: LocalDateParts?
        var receivedBefore: LocalDateParts?

        var isEmpty: Bool {
            subjectContains == nil && senderContains == nil && read == nil && receivedAfter == nil && receivedBefore == nil
        }
    }

    /// The `whose` test for the criteria, built only from constant fragments that refer to the
    /// script variables `qSubject`, `qSender`, `afterDate` and `beforeDate`. Cheap tests first.
    static func whoseClause(_ criteria: Criteria) -> String {
        var parts: [String] = []
        switch criteria.read {
        case .unreadOnly: parts.append("read status is false")
        case .readOnly: parts.append("read status is true")
        case nil: break
        }
        if criteria.receivedAfter != nil { parts.append("date received is greater than or equal to afterDate") }
        if criteria.receivedBefore != nil { parts.append("date received is less than beforeDate") }
        if criteria.senderContains != nil { parts.append("sender contains qSender") }
        if criteria.subjectContains != nil { parts.append("subject contains qSubject") }
        return parts.joined(separator: " and ")
    }

    /// argv: 1 scope mode, 2 account, 3 mailbox, 4 subject text, 5 sender text, 6 first wanted
    /// match (1-based), 7 count wanted, 8 max mailboxes, 9–12 received-after parts,
    /// 13–16 received-before parts (empty strings when unused).
    static func search(scope: Scope, criteria: Criteria, offset: Int, limit: Int) -> MailScript {
        precondition(!criteria.isEmpty, "search needs at least one criterion")
        var account = ""
        var mailbox = ""
        switch scope {
        case .mailbox(let a, let m):
            account = a
            mailbox = m
        case .accountInbox(let a):
            account = a
        case .allInboxes:
            break
        }
        let arguments = [
            scope.mode,
            account,
            mailbox,
            criteria.subjectContains ?? "",
            criteria.senderContains ?? "",
            String(offset + 1),
            String(limit),
            String(maxMailboxes),
        ] + (criteria.receivedAfter?.arguments ?? LocalDateParts.none)
          + (criteria.receivedBefore?.arguments ?? LocalDateParts.none)
        return MailScript(source: source(whose: whoseClause(criteria)), arguments: arguments, timeout: MailTimeouts.search)
    }

    static func source(whose: String) -> String {
        MailScriptLibrary.compose(sourceTemplate.replacingOccurrences(of: "__WHOSE__", with: whose))
    }

    /// Output: {"total": n, "searched": k, "skippedMailboxes": s, "failed": [account names],
    ///          "results": [{id, account, mailbox, subject, sender, date, read, flagIndex}]}
    private static let sourceTemplate = #"""
    on describeMessage(msgRef, acctLabel, boxLabel)
    	set vID to missing value
    	set vSubject to missing value
    	set vSender to missing value
    	set vReceived to missing value
    	set vRead to missing value
    	set vFlagIndex to missing value
    	tell application "Mail"
    		try
    			set vID to id of msgRef
    		end try
    		try
    			set vSubject to subject of msgRef
    		end try
    		try
    			set vSender to sender of msgRef
    		end try
    		try
    			set vReceived to date received of msgRef
    		end try
    		try
    			set vRead to read status of msgRef
    		end try
    		try
    			set vFlagIndex to flag index of msgRef
    		end try
    		if acctLabel is missing value then
    			try
    				set boxRef to mailbox of msgRef
    				set boxLabel to name of boxRef
    				set acctLabel to name of account of boxRef
    			end try
    		end if
    	end tell
    	set json to "{\"id\":" & my jsonScalar(vID)
    	set json to json & ",\"account\":" & my jsonString(acctLabel)
    	set json to json & ",\"mailbox\":" & my jsonString(boxLabel)
    	set json to json & ",\"subject\":" & my jsonString(vSubject)
    	set json to json & ",\"sender\":" & my jsonString(vSender)
    	set json to json & ",\"date\":" & my jsonDate(vReceived)
    	set json to json & ",\"read\":" & my jsonScalar(vRead)
    	set json to json & ",\"flagIndex\":" & my jsonScalar(vFlagIndex) & "}"
    	return json
    end describeMessage

    on run argv
    	set scopeMode to item 1 of argv
    	set acctName to item 2 of argv
    	set mbName to item 3 of argv
    	set qSubject to item 4 of argv
    	set qSender to item 5 of argv
    	set firstWanted to (item 6 of argv) as integer
    	set wantedCount to (item 7 of argv) as integer
    	set maxBoxes to (item 8 of argv) as integer
    	set afterDate to my makeDate(items 9 thru 12 of argv)
    	set beforeDate to my makeDate(items 13 thru 16 of argv)
    	set lastWanted to firstWanted + wantedCount - 1

    	-- Resolve the mailboxes to search: {box reference, account label, mailbox label}.
    	set targets to {}
    	set skippedBoxes to 0
    	tell application "Mail"
    		if scopeMode is "mailbox" then
    			set boxRef to mailbox mbName of account acctName
    			set end of targets to {boxRef, acctName, mbName}
    		else if scopeMode is "account_inbox" then
    			set acctRef to account acctName
    			set boxRef to missing value
    			try
    				repeat with childItem in (every mailbox of inbox)
    					set childRef to contents of childItem
    					if (name of account of childRef) is acctName then
    						set boxRef to childRef
    						exit repeat
    					end if
    				end repeat
    			end try
    			if boxRef is missing value then
    				try
    					set boxRef to mailbox "INBOX" of acctRef
    				on error
    					set boxRef to mailbox "Inbox" of acctRef
    				end try
    			end if
    			set boxLabel to missing value
    			try
    				set boxLabel to name of boxRef
    			end try
    			set end of targets to {boxRef, acctName, boxLabel}
    		else
    			set childBoxes to {}
    			try
    				set childBoxes to every mailbox of inbox
    			end try
    			if (count of childBoxes) is 0 then
    				-- Fall back to Mail's combined Inbox; account/mailbox are read per message.
    				set end of targets to {inbox, missing value, missing value}
    			else
    				repeat with childItem in childBoxes
    					if (count of targets) >= maxBoxes then
    						set skippedBoxes to skippedBoxes + 1
    					else
    						set childRef to contents of childItem
    						set acctLabel to missing value
    						set boxLabel to missing value
    						try
    							set acctLabel to name of account of childRef
    						end try
    						try
    							set boxLabel to name of childRef
    						end try
    						set end of targets to {childRef, acctLabel, boxLabel}
    					end if
    				end repeat
    			end if
    		end if
    	end tell

    	set totalMatches to 0
    	set searchedBoxes to 0
    	set failedBoxes to {}
    	set results to {}
    	repeat with targetItem in targets
    		set boxRef to item 1 of targetItem
    		set acctLabel to item 2 of targetItem
    		set boxLabel to item 3 of targetItem
    		try
    			tell application "Mail"
    				set matchRefs to my asList(every message of boxRef whose __WHOSE__)
    			end tell
    			set matchCount to count of matchRefs
    			set searchedBoxes to searchedBoxes + 1
    			set i0 to firstWanted - totalMatches
    			if i0 < 1 then set i0 to 1
    			set i1 to lastWanted - totalMatches
    			if i1 > matchCount then set i1 to matchCount
    			repeat with i from i0 to i1
    				set end of results to my describeMessage(item i of matchRefs, acctLabel, boxLabel)
    			end repeat
    			set totalMatches to totalMatches + matchCount
    		on error errText number errNumber
    			if scopeMode is not "all_inboxes" then error errText number errNumber
    			set end of failedBoxes to acctLabel
    		end try
    	end repeat

    	set json to "{\"total\":" & totalMatches & ",\"searched\":" & searchedBoxes & ",\"skippedMailboxes\":" & skippedBoxes
    	set json to json & ",\"failed\":" & my jsonStringList(failedBoxes)
    	set json to json & ",\"results\":[" & my joinList(results, ",") & "]}"
    	return json
    end run
    """#
}
