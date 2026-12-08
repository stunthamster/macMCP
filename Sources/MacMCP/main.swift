import Foundation

// stdout is the MCP channel; a vanished peer must surface as a write error, not kill us via SIGPIPE.
signal(SIGPIPE, SIG_IGN)

switch ServerMode.parse(Array(CommandLine.arguments.dropFirst())) {
case .run(let mode):
    let host = MCPHost(
        mode: mode,
        modules: mode.makeModules(),
        instructions: ServerInstructions.make(mode: mode)
    )
    exit(await host.run())
case .help:
    ServerLog.write(ServerMode.usage)
    exit(0)
case .version:
    print("macMCP \(MacMCPVersion.current)")
    exit(0)
case .usageError(let message):
    ServerLog.write("MacMCP: \(message)\n\n\(ServerMode.usage)")
    exit(64) // EX_USAGE
}
