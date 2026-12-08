import Foundation
import MCP

/// Calendar tools (EventKit). Arguments are validated before anything touches EventKit, and
/// access is requested lazily on the first valid call, never before the MCP handshake.
final class CalendarModule: ToolModule {
    let name = "calendar"
    let tools: [Tool]
    private let toolNames: Set<String>
    private let store: CalendarEventKitStore
    private let rateLimiter: RateLimiter
    private let access: LazyAccessGate

    init(store: CalendarEventKitStore = CalendarEventKitStore(), rateLimiter: RateLimiter = RateLimiter()) {
        self.store = store
        self.rateLimiter = rateLimiter
        self.tools = CalendarToolRegistry.allTools()
        self.toolNames = Set(tools.map(\.name))
        self.access = LazyAccessGate { try await store.requestAccess() }
    }

    func handle(name: String, arguments: [String: Value]?) async throws -> CallTool.Result? {
        guard toolNames.contains(name) else { return nil }
        do {
            switch name {
            case "calendar_list_calendars":
                _ = try CalendarArguments(arguments, tool: name)
                try await access.ensure()
                return ToolResult.text(CalendarFormatter.formatCalendars(await store.fetchCalendars()))

            case "calendar_get_events", "calendar_search_events":
                let request = try EventQueryRequest.parse(arguments, tool: name)
                try await access.ensure()
                let all = try await store.fetchEvents(request)
                let (shown, total) = EventOrdering.sortAndLimit(all, limit: request.limit)
                return ToolResult.text(CalendarFormatter.formatEventList(
                    shown, total: total, rangeStart: request.start, rangeEnd: request.end, query: request.query
                ))

            case "calendar_get_event":
                let request = try GetEventRequest.parse(arguments)
                try await access.ensure()
                return ToolResult.text(CalendarFormatter.formatEventDetail(try await store.fetchEventDetail(request.id)))

            case "calendar_create_event":
                return try await create(arguments)
            case "calendar_update_event":
                return try await update(arguments)
            case "calendar_delete_event":
                return try await delete(arguments)
            default:
                return nil
            }
        } catch let error as CalendarError {
            return ToolResult.error(error.description)
        }
    }

    // MARK: - Write tools

    private func create(_ arguments: [String: Value]?) async throws -> CallTool.Result {
        let request = try CreateEventRequest.parse(arguments)
        try await access.ensure()
        try await rateLimiter.checkCreate()
        let event = try await store.createEvent(request)
        await rateLimiter.recordCreate()
        AuditLog.record(
            "calendar_create_event",
            ids: ["id": event.id ?? "", "calendar": event.calendarID],
            attributes: [
                "all_day": .bool(event.isAllDay),
                "recurring": .bool(request.recurrence != nil),
                "alert": .bool(request.alertMinutes != nil),
            ]
        )
        return ToolResult.text(CalendarFormatter.formatCreated(event, request: request))
    }

    private func update(_ arguments: [String: Value]?) async throws -> CallTool.Result {
        let request = try UpdateEventRequest.parse(arguments)
        try await access.ensure()
        try await rateLimiter.checkWrite()
        let outcome = try await store.updateEvent(request)
        await rateLimiter.recordWrite()
        AuditLog.record(
            "calendar_update_event",
            ids: ["id": request.id.encoded, "new_id": outcome.event.id ?? ""],
            fields: outcome.updatedFields,
            attributes: ["span": .token(request.span.rawValue), "recurring": .bool(outcome.wasRecurring)]
        )
        return ToolResult.text(CalendarFormatter.formatUpdated(outcome))
    }

    private func delete(_ arguments: [String: Value]?) async throws -> CallTool.Result {
        let request = try DeleteEventRequest.parse(arguments)
        try await access.ensure()
        try await rateLimiter.checkDelete()
        let outcome = try await store.deleteEvent(request)
        await rateLimiter.recordDelete()
        AuditLog.record(
            "calendar_delete_event",
            ids: ["id": request.id.encoded],
            attributes: [
                "span": .token(request.span.rawValue),
                "recurring": .bool(outcome.wasRecurring),
                "whole_series": .bool(outcome.wasRecurring && request.span == .future && outcome.wasFirstOccurrence),
            ]
        )
        return ToolResult.text(CalendarFormatter.formatDeleted(outcome))
    }
}
