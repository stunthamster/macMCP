import Foundation
import MCP
@testable import MacMCP
import Testing

@Suite("Mail tool registry")
struct MailRegistryTests {
    static let tools = MailToolRegistry.allTools()
    static let expectedNames = [
        "check_permissions", "mail_list_accounts", "mail_list_mailboxes", "mail_list_messages",
        "mail_read_message", "mail_search_messages", "mail_get_unread_count", "mail_set_flag",
        "mail_mark_read", "mail_move_message", "mail_create_draft",
    ]

    func schema(_ tool: Tool) -> [String: Value] {
        if case .object(let object) = tool.inputSchema { return object }
        return [:]
    }

    func properties(_ tool: Tool) -> [String: Value] {
        if case .object(let props)? = schema(tool)["properties"] { return props }
        return [:]
    }

    func tool(_ name: String) throws -> Tool {
        try #require(Self.tools.first { $0.name == name })
    }

    @Test("Names are unique and stable")
    func names() {
        let names = Self.tools.map(\.name)
        #expect(names == Self.expectedNames)
        #expect(Set(names).count == names.count)
    }

    @Test("Every tool has a title, read-only/destructive hints and a description")
    func annotated() {
        for tool in Self.tools {
            #expect(tool.annotations.title?.isEmpty == false, "\(tool.name) has no title")
            #expect(tool.annotations.readOnlyHint != nil, "\(tool.name) has no readOnlyHint")
            #expect(tool.annotations.destructiveHint != nil, "\(tool.name) has no destructiveHint")
            #expect(tool.annotations.idempotentHint != nil, "\(tool.name) has no idempotentHint")
            #expect((tool.description ?? "").count > 30, "\(tool.name) needs a description")
        }
    }

    @Test("Annotation classes")
    func classes() throws {
        let readOnly = ["check_permissions", "mail_list_accounts", "mail_list_mailboxes", "mail_list_messages", "mail_read_message", "mail_search_messages", "mail_get_unread_count"]
        for name in readOnly {
            #expect(try tool(name).annotations.readOnlyHint == true, "\(name)")
        }
        for name in ["mail_list_messages", "mail_read_message", "mail_search_messages"] {
            #expect(try tool(name).annotations.openWorldHint == true, "\(name) returns third-party content")
        }
        for name in ["mail_set_flag", "mail_mark_read"] {
            let a = try tool(name).annotations
            #expect(a.readOnlyHint == false && a.destructiveHint == false && a.idempotentHint == true, "\(name)")
        }
        let move = try tool("mail_move_message").annotations
        #expect(move.readOnlyHint == false && move.destructiveHint == true && move.idempotentHint == false)
        let draft = try tool("mail_create_draft").annotations
        #expect(draft.readOnlyHint == false && draft.destructiveHint == false && draft.idempotentHint == false)
    }

    @Test("Every schema is a closed object whose required keys exist")
    func schemas() {
        for tool in Self.tools {
            let s = schema(tool)
            #expect(s["type"] == .string("object"), "\(tool.name)")
            #expect(s["additionalProperties"] == .bool(false), "\(tool.name) must set additionalProperties false")
            let props = properties(tool)
            if case .array(let required)? = s["required"] {
                for key in required {
                    guard case .string(let k) = key else { Issue.record("non-string required key"); continue }
                    #expect(props[k] != nil, "\(tool.name) requires unknown key \(k)")
                }
            }
            for (key, value) in props {
                guard case .object(let p) = value else { Issue.record("\(tool.name).\(key) is not an object"); continue }
                #expect(p["description"] != nil, "\(tool.name).\(key) has no description")
                if p["type"] == .string("integer") {
                    #expect(p["minimum"] != nil && p["maximum"] != nil, "\(tool.name).\(key) needs bounds")
                }
            }
        }
    }

    @Test("Flag colour is an enum of the eight colours; flag_index is gone")
    func colorEnum() throws {
        let props = properties(try tool("mail_set_flag"))
        #expect(props["flag_index"] == nil)
        guard case .object(let color)? = props["color"], case .array(let values)? = color["enum"] else {
            Issue.record("color enum missing"); return
        }
        #expect(values == MailFlagColor.allNames.map { .string($0) })
    }

    @Test("Draft tool says it never sends; dates are described as local-time friendly")
    func descriptions() throws {
        #expect(try tool("mail_create_draft").description?.contains("NEVER sends") == true)
        let props = properties(try tool("mail_search_messages"))
        guard case .object(let after)? = props["received_after"], case .string(let text)? = after["description"] else {
            Issue.record("received_after missing"); return
        }
        #expect(text.contains("without offset"))
        #expect(try tool("mail_list_messages").description?.contains("include_preview") == true)
    }

    @Test("allowedArguments mirrors the schemas")
    func allowed() throws {
        for tool in Self.tools {
            #expect(MailToolRegistry.allowedArguments[tool.name] == Set(properties(tool).keys))
        }
        #expect(MailToolRegistry.allowedArguments["mail_read_message"] == ["account_name", "mailbox_name", "message_id", "body_offset", "max_length"])
    }

    @Test("Unknown arguments are rejected before anything runs")
    func unknownArgumentViaModule() async throws {
        // Fails in MailArguments.init, before any script is built or run.
        let module = MailModule()
        let result = try await module.handle(name: "mail_set_flag", arguments: [
            "account_name": .string("W"), "mailbox_name": .string("I"), "message_id": .int(1), "flag_index": .int(0),
        ])
        let text = result?.content.compactMap { if case .text(let t, _, _) = $0 { return t } else { return nil } }.joined() ?? ""
        #expect(result?.isError == true)
        #expect(text.contains("unknown parameter 'flag_index'"))
        #expect(try await module.handle(name: "reminders_list_lists", arguments: nil) == nil)
    }
}

@Suite("Mail argument validation")
struct MailArgumentTests {
    func args(_ values: [String: Value], tool: String) throws -> MailArguments {
        try MailArguments(values, allowed: MailToolRegistry.allowedArguments[tool] ?? [])
    }

    @Test("Unknown keys, wrong types and ranges produce precise errors")
    func errors() throws {
        #expect(throws: MailInputError.unknownParameter(name: "bogus", allowed: ["account_name"])) {
            try MailArguments(["bogus": .int(1)], allowed: ["account_name"])
        }
        let a = try args(["limit": .int(500), "offset": .string("x"), "include_preview": .string("yes")], tool: "mail_list_messages")
        #expect(throws: MailInputError.outOfRange(parameter: "limit", min: 1, max: 100)) { try a.int("limit", default: 25, range: 1...100) }
        #expect(throws: MailInputError.wrongType(parameter: "offset", expected: "an integer")) { try a.int("offset", default: 0, range: 0...10) }
        #expect(throws: MailInputError.wrongType(parameter: "include_preview", expected: "a boolean")) { try a.bool("include_preview", default: false) }

        let b = try args(["limit": .double(10), "include_preview": .string("TRUE"), "account_name": .string("  ")], tool: "mail_list_messages")
        #expect(try b.int("limit", default: 25, range: 1...100) == 10)
        #expect(try b.bool("include_preview", default: false) == true)
        #expect(throws: InputValidation.ValidationError.self) { try b.requiredString("account_name") }
        #expect(throws: InputValidation.ValidationError.self) { try b.requiredString("mailbox_name") }
        #expect(try b.optionalString("account_name") == nil)
        #expect(try b.int("offset", default: 7, range: 0...10) == 7)

        let c = try args(["account_name": .string("A\u{0}B")], tool: "mail_list_mailboxes")
        #expect(throws: InputValidation.ValidationError.self) { try c.requiredString("account_name") }
        #expect(MailInputError.unknownParameter(name: "x\ny", allowed: []).description.contains("x y"))
    }

    @Test("Colour enum and dates")
    func enumAndDates() throws {
        let a = try args(["color": .string("Purple")], tool: "mail_set_flag")
        #expect(try a.requiredEnum("color", MailFlagColor.self) == .purple)
        let bad = try args(["color": .string("pink")], tool: "mail_set_flag")
        #expect(throws: InputValidation.ValidationError.self) { try bad.requiredEnum("color", MailFlagColor.self) }

        let d = try args(["received_after": .string("2026-03-15T09:00"), "received_before": .string("tomorrow")], tool: "mail_search_messages")
        #expect(try d.optionalDate("received_after")?.hasExplicitOffset == false)
        #expect(throws: InputValidation.ValidationError.self) { try d.optionalDate("received_before") }
    }

    @Test("Search filter descriptions sanitize the query text")
    func filterDescriptions() {
        let filters = MailModule.filterDescriptions(subject: "a\nb", sender: nil, unread: true, after: nil, before: nil)
        #expect(filters == ["subject containing \"a b\"", "unread"])
    }

    @Test("Move refuses Trash/Junk/Drafts/Outbox by name, including nested and case variants")
    func blockedNames() {
        for name in ["Trash", "Deleted Messages", "[Gmail]/Trash", "[Gmail]/Spam", "Junk", "junk e-mail", "Outbox", "Drafts", " Bin "] {
            #expect(MoveMessageScript.isBlockedName(name), "\(name)")
        }
        for name in ["Archive", "INBOX", "Receipts/2026", "Trash talk", "Projects/Drafting"] {
            #expect(!MoveMessageScript.isBlockedName(name), "\(name)")
        }
        #expect(MoveMessageScript.isOutboxName("Outbox") && MoveMessageScript.isOutboxName("x/OUTBOX") && !MoveMessageScript.isOutboxName("Out"))
    }
}

@Suite("Mail draft validation")
struct MailDraftTests {
    func request(_ values: [String: Value]) throws -> MailDraftRequest {
        try MailDraftRequest(MailArguments(values, allowed: MailToolRegistry.allowedArguments["mail_create_draft"] ?? []))
    }

    @Test("A valid draft is normalised")
    func valid() throws {
        let draft = try request([
            "to": .array([.string(" a@example.com "), .string("b@example.org")]),
            "cc": .array([.string("c@example.net")]),
            "subject": .string("Lunch"),
            "body": .string("Line 1\r\nLine 2\rLine 3\n\tIndented"),
        ])
        #expect(draft == MailDraftRequest(to: ["a@example.com", "b@example.org"], cc: ["c@example.net"], subject: "Lunch", body: "Line 1\nLine 2\nLine 3\n\tIndented", openWindow: false))
        #expect(try request(["subject": .string("Note to self")]).to.isEmpty)
    }

    @Test("Invalid drafts are rejected")
    func invalid() throws {
        #expect(throws: MailInputError.self) { try request([:]) }
        #expect(throws: MailInputError.self) { try request(["body": .string("  \n ")]) }
        #expect(throws: MailInputError.self) { try request(["to": .array([.string("Ann <a@example.com>")])]) }
        #expect(throws: MailInputError.self) { try request(["to": .array([.string("a@example.com, b@example.com")])]) }
        #expect(throws: MailInputError.self) { try request(["to": .string("a@example.com")]) }
        #expect(throws: MailInputError.self) { try request(["to": .array([.int(1)])]) }
        let many = Value.array((0...MailDraftLimits.maxRecipients).map { .string("u\($0)@example.com") })
        #expect(throws: MailInputError.self) { try request(["to": many]) }
        #expect(throws: InputValidation.ValidationError.self) { try request(["subject": .string("a\nBcc: evil@example.com")]) }
        #expect(throws: InputValidation.ValidationError.self) { try request(["subject": .string(String(repeating: "s", count: MailDraftLimits.maxSubject + 1))]) }
        #expect(throws: InputValidation.ValidationError.self) { try request(["body": .string(String(repeating: "b", count: MailDraftLimits.maxBody + 1))]) }
        #expect(throws: InputValidation.ValidationError.self) { try request(["body": .string("bell\u{7}")]) }
        #expect(throws: MailInputError.self) { try request(["send": .bool(true), "to": .array([.string("a@example.com")])]) }
    }
}
