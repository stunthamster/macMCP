import Foundation
@testable import MacMCP
import Testing

/// These tests run real `osascript` but only plain AppleScript (no `tell application`),
/// so they need no Automation permission and show no prompts.
@Suite("AppleScriptRunner", .timeLimit(.minutes(1)))
struct AppleScriptRunnerTests {
    @Test("Returns stdout, trimmed")
    func simple() async throws {
        let runner = AppleScriptRunner()
        #expect(try await runner.run(script: "return \"héllo ✓\"") == "héllo ✓")
    }

    @Test("A script that sleeps past the timeout returns .timeout promptly")
    func timeout() async throws {
        let runner = AppleScriptRunner(timeoutSeconds: 1.0, killGraceSeconds: 1.0)
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await runner.run(script: "delay 5\nreturn \"late\"")
            Issue.record("expected timeout")
        } catch AppleScriptError.timeout {
            // expected
        }
        let elapsed = clock.now - start
        #expect(elapsed < .seconds(4), "took \(elapsed)")
    }

    @Test("Output larger than the pipe buffer (>200 KB) completes")
    func largeOutput() async throws {
        let runner = AppleScriptRunner(timeoutSeconds: 20)
        let script = """
        set s to "0123456789"
        repeat 15 times
            set s to s & s
        end repeat
        return s
        """
        let output = try await runner.run(script: script)
        #expect(output.utf8.count == 10 * 32_768) // 327,680 bytes
        #expect(output.hasPrefix("0123456789"))
    }

    @Test("Large stderr while stdout is also written does not deadlock")
    func largeStderr() async throws {
        let runner = AppleScriptRunner(timeoutSeconds: 20)
        let script = """
        set s to "abcdefghij"
        repeat 15 times
            set s to s & s
        end repeat
        log s
        return "done"
        """
        #expect(try await runner.run(script: script) == "done")
    }

    @Test("Arguments arrive in `on run argv` verbatim")
    func arguments() async throws {
        let runner = AppleScriptRunner()
        let script = """
        on run argv
            set AppleScript's text item delimiters to "|"
            set out to argv as text
            set AppleScript's text item delimiters to ""
            return out
        end run
        """
        let args = [#"a "quoted" \ value"#, "-e", "", "ünïcødé 👨‍👩‍👧", #"" & (do shell script "echo pwned") & ""#]
        let output = try await runner.run(script: script, arguments: args)
        #expect(output == args.joined(separator: "|"))
    }

    @Test("Arguments containing NUL are rejected before launch")
    func nulArgument() async {
        let runner = AppleScriptRunner()
        await #expect(throws: AppleScriptError.self) {
            try await runner.run(script: "return 1", arguments: ["ok", "bad\u{0000}"])
        }
    }

    @Test("Script errors do not leak stderr text into the description")
    func errorDescription() async throws {
        let runner = AppleScriptRunner()
        do {
            _ = try await runner.run(script: "error \"SECRET email content\" number -1728")
            Issue.record("expected failure")
        } catch let error as AppleScriptError {
            #expect(error.errorNumber == -1728)
            #expect(!error.description.contains("SECRET"))
            #expect(error.description.contains("-1728"))
        }
    }

    @Test("runJSON decodes, and decode failures do not leak raw output")
    func runJSON() async throws {
        struct Item: Decodable { let name: String; let n: Int }
        let runner = AppleScriptRunner()
        let item = try await runner.runJSON(Item.self, script: #"return "{\"name\": \"x\", \"n\": 3}""#)
        #expect(item.name == "x" && item.n == 3)

        do {
            _ = try await runner.runJSON(Item.self, script: #"return "{\"name\": \"PRIVATE BODY TEXT\", \"n\": \"oops\"}""#)
            Issue.record("expected decoding failure")
        } catch let error as AppleScriptError {
            guard case .jsonDecodingFailed = error else { Issue.record("wrong error \(error)"); return }
            #expect(!error.description.contains("PRIVATE"))
            #expect(error.description.contains("'n'"))
        }
    }

    @Test("Scripts run one at a time")
    func serialized() async throws {
        let runner = AppleScriptRunner()
        let clock = ContinuousClock()
        let start = clock.now
        async let a = runner.run(script: "delay 0.6\nreturn 1")
        async let b = runner.run(script: "delay 0.6\nreturn 2")
        let results = try await [a, b]
        #expect(results.sorted() == ["1", "2"])
        #expect(clock.now - start >= .milliseconds(1150))
    }

    @Test("Cancelling the calling task terminates the script")
    func cancellation() async throws {
        let runner = AppleScriptRunner(timeoutSeconds: 30, killGraceSeconds: 1)
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { try await runner.run(script: "delay 10\nreturn 1") }
        try await Task.sleep(for: .milliseconds(500))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(4))
        // The runner is usable afterwards.
        #expect(try await runner.run(script: "return 7") == "7")
    }

    @Test("Output over the byte limit is refused")
    func outputLimit() async {
        let runner = AppleScriptRunner(maxOutputBytes: 50_000)
        let script = """
        set s to "0123456789"
        repeat 14 times
            set s to s & s
        end repeat
        return s
        """
        do {
            _ = try await runner.run(script: script)
            Issue.record("expected outputTooLarge")
        } catch AppleScriptError.outputTooLarge {
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test("parseErrorNumber")
    func parseErrorNumber() {
        #expect(AppleScriptError.parseErrorNumber("12:30: execution error: Mail got an error: Can’t get account \"x\". (-1728)\n") == -1728)
        #expect(AppleScriptError.parseErrorNumber("no number here") == nil)
    }
}
