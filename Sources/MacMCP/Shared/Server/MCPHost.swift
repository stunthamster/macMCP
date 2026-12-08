import Foundation
import MCP
import Synchronization

/// The single MCP server: composes `ToolModule`s, serves ListTools/CallTool over stdio and maps
/// module errors to tool error results in one place.
final class MCPHost: Sendable {
    let mode: ServerMode
    let modules: [any ToolModule]
    private let server: Server
    private let allTools: [Tool]
    private let routes: [String: Int]
    private let inFlight = Mutex(0)

    init(mode: ServerMode, modules: [any ToolModule], instructions: String?) {
        self.mode = mode
        self.modules = modules

        var routes: [String: Int] = [:]
        var allTools: [Tool] = []
        for (index, module) in modules.enumerated() {
            for tool in module.tools {
                precondition(routes[tool.name] == nil, "Duplicate tool name '\(tool.name)' in module '\(module.name)'")
                routes[tool.name] = index
                allTools.append(tool)
            }
        }
        self.routes = routes
        self.allTools = allTools

        self.server = Server(
            name: mode.serverName,
            version: MacMCPVersion.current,
            instructions: instructions,
            capabilities: .init(tools: .init(listChanged: false))
        )
    }

    /// Serve until stdin closes. Returns a process exit code.
    func run() async -> Int32 {
        let tools = allTools
        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: tools)
        }
        await server.withMethodHandler(CallTool.self) { [self] params in
            inFlight.withLock { $0 += 1 }
            defer { inFlight.withLock { $0 -= 1 } }
            return await dispatch(name: params.name, arguments: params.arguments)
        }

        do {
            try await server.start(transport: StdioTransport())
        } catch {
            ServerLog.error("Failed to start server: \(type(of: error))")
            return 1
        }
        ServerLog.info("\(mode.serverName) \(MacMCPVersion.current) started with \(allTools.count) tools")
        await server.waitUntilCompleted()
        await drainAfterEOF()
        return 0
    }

    /// stdin closed. Requests are answered on separate tasks, so give responses that are already
    /// being produced a bounded chance to be written before the process exits.
    private func drainAfterEOF() async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        try? await Task.sleep(for: .milliseconds(200)) // SDK-handled requests (initialize, tools/list)
        while inFlight.withLock({ $0 }) > 0, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Route a call to its module and convert thrown errors into error results.
    func dispatch(name: String, arguments: [String: Value]?) async -> CallTool.Result {
        guard let index = routes[name] else {
            return ToolResult.error("Unknown tool: \(UntrustedContent.inline(name, maxLength: 100))")
        }
        do {
            if let result = try await modules[index].handle(name: name, arguments: arguments) {
                return result
            }
            return ToolResult.error("Unknown tool: \(UntrustedContent.inline(name, maxLength: 100))")
        } catch let error as InputValidation.ValidationError {
            return ToolResult.error("Validation error: \(error.description)")
        } catch let error as AppleScriptError {
            return ToolResult.error("Error: \(error.description)")
        } catch let error as EventKitError {
            return ToolResult.error("Error: \(error.description)")
        } catch let error as RateLimitError {
            return ToolResult.error("Error: \(error.description)")
        } catch is CancellationError {
            return ToolResult.error("Error: the request was cancelled.")
        } catch {
            // Do not reveal internals to the model; keep a minimal local trace.
            let ns = error as NSError
            ServerLog.error("Unhandled error in \(name): \(type(of: error)) (\(ns.domain) \(ns.code))")
            return ToolResult.error("Error: an internal error occurred while running \(name).")
        }
    }
}
