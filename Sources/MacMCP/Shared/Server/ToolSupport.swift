import MCP

/// Builders for tool results that avoid the deprecated `Tool.Content.text(_:)`.
enum ToolResult {
    /// A successful result with one text block.
    static func text(_ text: String) -> CallTool.Result {
        CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)])
    }

    /// An error result (`isError: true`) with one text block. Do not put raw untrusted content in it.
    static func error(_ message: String) -> CallTool.Result {
        CallTool.Result(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }
}

/// Builders for `Tool.Annotations`. All values are hints to the client.
///
/// ```swift
/// Tool(name: "reminders_list_lists", description: "...", inputSchema: ...,
///      annotations: ToolAnnotations.readOnly("List reminder lists"))
/// Tool(name: "reminders_delete_reminder", ..., annotations: ToolAnnotations.destructive("Delete reminder"))
/// ```
enum ToolAnnotations {
    /// Reads only. `openWorld`: true when results come from third parties (e.g. email content).
    static func readOnly(_ title: String, openWorld: Bool = false) -> Tool.Annotations {
        Tool.Annotations(title: title, readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: openWorld)
    }

    /// Modifies state without destroying anything (create, flag, update fields).
    static func additive(_ title: String, idempotent: Bool = false, openWorld: Bool = false) -> Tool.Annotations {
        Tool.Annotations(title: title, readOnlyHint: false, destructiveHint: false, idempotentHint: idempotent, openWorldHint: openWorld)
    }

    /// May delete or overwrite data.
    static func destructive(_ title: String, idempotent: Bool = false, openWorld: Bool = false) -> Tool.Annotations {
        Tool.Annotations(title: title, readOnlyHint: false, destructiveHint: true, idempotentHint: idempotent, openWorldHint: openWorld)
    }
}

/// A group of tools served by the host (`MCPHost`). One per domain: Mail, Reminders, Calendar.
///
/// Modules must not request OS permissions in `init`; do it lazily on the first tool call
/// (see `LazyAccessGate`), so the MCP handshake never waits on a permission dialog.
protocol ToolModule: Sendable {
    /// Short module name, e.g. "mail".
    var name: String { get }
    /// The tools this module serves. Names must be unique across all modules.
    var tools: [Tool] { get }
    /// Handle a call. Return nil if `name` is not one of this module's tools.
    /// Throw `ValidationError`, `AppleScriptError`, `EventKitError` or `RateLimitError` for the
    /// host to map to an error result; anything else becomes a generic internal error.
    func handle(name: String, arguments: [String: Value]?) async throws -> CallTool.Result?
}

/// Runs an OS access request at most once at a time, on demand.
///
/// Concurrent first calls share a single request (so the user sees one dialog). Nothing is cached:
/// each `ensure()` re-runs the request closure, which should return quickly when access is
/// already granted (e.g. `EKEventStore.authorizationStatus` check) and throw when denied.
actor LazyAccessGate {
    private let request: @Sendable () async throws -> Void
    private var inFlight: Task<Void, Error>?

    init(_ request: @escaping @Sendable () async throws -> Void) {
        self.request = request
    }

    func ensure() async throws {
        if let inFlight {
            try await inFlight.value
            return
        }
        let task = Task { try await request() }
        inFlight = task
        defer { inFlight = nil }
        try await task.value
    }
}
