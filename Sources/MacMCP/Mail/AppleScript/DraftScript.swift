enum DraftScript {
    /// Create an outgoing message and save it to Drafts. The script contains no `send` command:
    /// it can only save. argv: 1 subject, 2 body, 3 To addresses (one per line), 4 Cc addresses
    /// (one per line), 5 "true" to show the compose window.
    static func create(subject: String, body: String, to: [String], cc: [String], showWindow: Bool) -> MailScript {
        MailScript(
            source: source,
            arguments: [
                subject,
                body,
                to.joined(separator: "\n"),
                cc.joined(separator: "\n"),
                showWindow ? "true" : "false",
            ],
            timeout: MailTimeouts.mutate
        )
    }

    static let source = #"""
    on run argv
    	set draftSubject to item 1 of argv
    	set draftBody to item 2 of argv
    	set toList to paragraphs of (item 3 of argv)
    	set ccList to paragraphs of (item 4 of argv)
    	set showWindow to ((item 5 of argv) is "true")
    	tell application "Mail"
    		set newDraft to make new outgoing message with properties {subject:draftSubject, content:draftBody, visible:showWindow}
    		tell newDraft
    			repeat with addrItem in toList
    				make new to recipient at end of to recipients with properties {address:(contents of addrItem)}
    			end repeat
    			repeat with addrItem in ccList
    				make new cc recipient at end of cc recipients with properties {address:(contents of addrItem)}
    			end repeat
    		end tell
    		save newDraft
    	end tell
    	return "{\"status\":\"saved\"}"
    end run
    """#
}
