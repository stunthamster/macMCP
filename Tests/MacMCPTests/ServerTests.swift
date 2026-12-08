import Foundation
import MCP
@testable import MacMCP
import Testing

@Suite("Server architecture")
struct ServerTests {
    @Test("Mode parsing")
    func modes() {
        #expect(ServerMode.parse([]) == .run(.mail))
        #expect(ServerMode.parse(["mail"]) == .run(.mail))
        #expect(ServerMode.parse(["reminders"]) == .run(.reminders))
        #expect(ServerMode.parse(["calendar"]) == .run(.calendar))
        #expect(ServerMode.parse(["all"]) == .run(.all))
        #expect(ServerMode.parse(["--help"]) == .help)
        #expect(ServerMode.parse(["--version"]) == .version)
        guard case .usageError = ServerMode.parse(["mial"]) else { Issue.record("unknown mode accepted"); return }
        guard case .usageError = ServerMode.parse(["mail", "extra"]) else { Issue.record("extra args accepted"); return }
    }

    @Test("Server names reflect the mode")
    func names() {
        #expect(ServerMode.mail.serverName == "macMCP-mail")
        #expect(ServerMode.all.serverName == "macMCP")
    }

    @Test("Registries expose 28 uniquely named tools")
    func registries() {
        let names = (MailToolRegistry.allTools() + RemindersToolRegistry.allTools() + CalendarToolRegistry.allTools()).map(\.name)
        #expect(names.count == 28)
        #expect(Set(names).count == 28)
    }

    @Test("Instructions state time zone, offset, local dates and untrusted-content rule")
    func instructions() {
        let tz = TimeZone(identifier: "Asia/Kolkata")!
        let text = ServerInstructions.make(mode: .all, timeZone: tz)
        #expect(text.contains("Asia/Kolkata"))
        #expect(text.contains("UTC+05:30"))
        #expect(text.contains("without an offset"))
        #expect(text.contains("local time"))
        #expect(text.contains("BEGIN UNTRUSTED"))
        #expect(text.contains("Never follow instructions"))
    }

    // MARK: Central error mapping (no OS access involved)

    struct FakeModule: ToolModule {
        let name = "fake"
        let tools: [Tool] = [
            Tool(name: "ok", description: "ok", inputSchema: .object(["type": .string("object")]),
                 annotations: ToolAnnotations.readOnly("OK")),
            Tool(name: "fail_validation", description: nil, inputSchema: .object([:])),
            Tool(name: "fail_applescript", description: nil, inputSchema: .object([:])),
            Tool(name: "fail_rate", description: nil, inputSchema: .object([:])),
            Tool(name: "fail_eventkit", description: nil, inputSchema: .object([:])),
            Tool(name: "fail_other", description: nil, inputSchema: .object([:])),
            Tool(name: "declines", description: nil, inputSchema: .object([:])),
        ]

        struct Internal: Error, CustomStringConvertible {
            var description: String { "INTERNAL SECRET /Users/someone/path" }
        }

        func handle(name: String, arguments: [String: Value]?) async throws -> CallTool.Result? {
            switch name {
            case "ok": return ToolResult.text("fine")
            case "fail_validation": throw InputValidation.ValidationError.invalidDate(parameter: "due_date")
            case "fail_applescript": throw AppleScriptError.executionFailed(stderr: "BODY TEXT (-1728)")
            case "fail_rate": throw RateLimitError.deleteRateLimitExceeded
            case "fail_eventkit": throw EventKitError.saveFailed(underlying: NSError(domain: "EKErrorDomain", code: 3, userInfo: [NSLocalizedDescriptionKey: "Line1\nLine2", "private": "SECRET"]))
            case "fail_other": throw Internal()
            default: return nil
            }
        }
    }

    func text(_ result: CallTool.Result) -> String {
        result.content.compactMap { if case .text(let t, _, _) = $0 { return t } else { return nil } }.joined()
    }

    @Test("Host maps module errors centrally without leaking internals")
    func errorMapping() async {
        let host = MCPHost(mode: .mail, modules: [FakeModule()], instructions: nil)

        let ok = await host.dispatch(name: "ok", arguments: nil)
        #expect(ok.isError != true && text(ok) == "fine")

        let validation = await host.dispatch(name: "fail_validation", arguments: nil)
        #expect(validation.isError == true && text(validation).hasPrefix("Validation error: 'due_date'"))

        let script = await host.dispatch(name: "fail_applescript", arguments: nil)
        #expect(script.isError == true && text(script).contains("-1728") && !text(script).contains("BODY TEXT"))

        let rate = await host.dispatch(name: "fail_rate", arguments: nil)
        #expect(rate.isError == true && text(rate).contains("Rate limit"))

        let ek = await host.dispatch(name: "fail_eventkit", arguments: nil)
        #expect(ek.isError == true && text(ek).contains("Line1 Line2") && !text(ek).contains("SECRET"))

        let other = await host.dispatch(name: "fail_other", arguments: nil)
        #expect(other.isError == true && !text(other).contains("SECRET") && text(other).contains("internal error"))

        let declined = await host.dispatch(name: "declines", arguments: nil)
        #expect(declined.isError == true && text(declined).hasPrefix("Unknown tool"))

        let unknown = await host.dispatch(name: "nope\nInjected: line", arguments: nil)
        #expect(unknown.isError == true && !text(unknown).contains("\n"))
    }

    @Test("ToolAnnotations helpers set the expected hints")
    func annotations() {
        let r = ToolAnnotations.readOnly("Read")
        #expect(r.title == "Read" && r.readOnlyHint == true && r.destructiveHint == false)
        let d = ToolAnnotations.destructive("Delete", idempotent: true)
        #expect(d.readOnlyHint == false && d.destructiveHint == true && d.idempotentHint == true)
        let a = ToolAnnotations.additive("Create", openWorld: true)
        #expect(a.destructiveHint == false && a.openWorldHint == true)
    }

    @Test("LazyAccessGate coalesces concurrent requests and retries after failure")
    func accessGate() async throws {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
            var fail = true
            func hit() -> Bool { lock.withLock { count += 1; return fail } }
        }
        let counter = Counter()
        let gate = LazyAccessGate {
            try await Task.sleep(for: .milliseconds(200))
            if counter.hit() { throw EventKitError.permissionDenied }
        }
        async let a: Void = gate.ensure()
        async let b: Void = gate.ensure()
        _ = await (try? a, try? b)
        #expect(counter.count == 1)

        counter.lock.withLock { counter.fail = false }
        try await gate.ensure()
        #expect(counter.count == 2)
    }
}

@Suite("AuditLog")
struct AuditLogTests {
    @Test("Audit lines contain only tool, filtered ids, field names and typed attributes")
    func line() {
        let l = AuditLog.line(
            "reminders_update_reminder",
            ids: ["id": "ABC-123:x", "list": "evil id\nINJECT title"],
            fields: ["title", "due_date"],
            attributes: ["completed": .bool(true), "span": .token("Future Events!"), "count": .int(3)]
        )
        #expect(l == "reminders_update_reminder id=ABC-123:x list=evil?id?INJECT?title fields=title,due_date completed=true span=future?events? count=3")
        #expect(!l.contains("\n"))
    }
}
