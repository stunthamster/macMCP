@preconcurrency import EventKit
import Foundation

/// The only Calendar code that touches EventKit. Decisions (timing maths, occurrence matching,
/// ordering, recurrence validation, name resolution) live in pure helpers that are unit-tested;
/// this type maps between them and EKEventStore.
actor CalendarEventKitStore {
    private let store = EKEventStore()

    // MARK: - Authorization

    func requestAccess() async throws {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return
        case .restricted:
            throw EventKitError.accessRestricted
        case .denied:
            throw EventKitError.permissionDenied
        case .notDetermined, .writeOnly:
            guard try await store.requestFullAccessToEvents() else { throw EventKitError.permissionDenied }
        @unknown default:
            guard try await store.requestFullAccessToEvents() else { throw EventKitError.permissionDenied }
        }
    }

    // MARK: - Calendars

    func fetchCalendars() -> [CalendarInfo] {
        store.calendars(for: .event)
            .sorted { ($0.source?.title ?? "", $0.title) < ($1.source?.title ?? "", $1.title) }
            .map { cal in
                CalendarInfo(
                    id: cal.calendarIdentifier,
                    title: cal.title,
                    color: cal.cgColor.flatMap(Self.hexColor),
                    type: Self.calendarTypeName(cal.type),
                    sourceName: cal.source?.title ?? "Unknown",
                    isReadOnly: !cal.allowsContentModifications,
                    isSubscribed: cal.type == .subscription
                )
            }
    }

    private func calendar(for selector: CalendarSelector) throws -> EKCalendar {
        switch selector {
        case .id(let id):
            guard let cal = store.calendar(withIdentifier: id) else {
                throw EventKitError.calendarNotFound(id: id)
            }
            return cal
        case .name(let name):
            let calendars = store.calendars(for: .event)
            switch CalendarNameResolver.resolve(name, calendars: calendars.map { ($0.calendarIdentifier, $0.title) }) {
            case .found(let id):
                guard let cal = calendars.first(where: { $0.calendarIdentifier == id }) else {
                    throw CalendarError.calendarNotFound(name: name)
                }
                return cal
            case .notFound:
                throw CalendarError.calendarNotFound(name: name)
            case .ambiguous(let count):
                throw CalendarError.ambiguousCalendarName(name: name, count: count)
            }
        }
    }

    private func writableCalendar(for selector: CalendarSelector?) throws -> EKCalendar {
        let cal: EKCalendar
        if let selector {
            cal = try calendar(for: selector)
        } else {
            guard let def = store.defaultCalendarForNewEvents else { throw CalendarError.noDefaultCalendar }
            cal = def
        }
        guard cal.allowsContentModifications else { throw CalendarError.readOnlyCalendar(name: cal.title) }
        return cal
    }

    // MARK: - Reading

    /// All occurrences overlapping the range (unsorted, unlimited; the caller sorts then limits).
    func fetchEvents(_ request: EventQueryRequest) throws -> [CalendarEvent] {
        let calendars = try request.calendar.map { [try calendar(for: $0)] }
        let predicate = store.predicateForEvents(withStart: request.start, end: request.end, calendars: calendars)
        var events = store.events(matching: predicate)
        if let query = request.query {
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            events = events.filter { e in
                [e.title, e.notes, e.location].contains { $0?.range(of: query, options: options) != nil }
            }
        }
        return events.map(mapEvent)
    }

    func fetchEventDetail(_ id: EventOccurrenceID) throws -> CalendarEventDetail {
        mapEventDetail(try resolveOccurrence(id).event)
    }

    // MARK: - Occurrence resolution

    private struct ResolvedOccurrence {
        let event: EKEvent
        let isRecurring: Bool
        let isFirstOccurrence: Bool
    }

    /// Find the exact occurrence an ID refers to. Never falls back to another occurrence or the
    /// series master: if the occurrence is gone, this throws.
    private func resolveOccurrence(_ id: EventOccurrenceID) throws -> ResolvedOccurrence {
        // For a recurring event this returns the first occurrence of the series.
        guard let first = store.event(withIdentifier: id.eventIdentifier) else {
            throw CalendarError.eventNotFound
        }
        guard first.hasRecurrenceRules || first.isDetached else {
            // A single event is identified by its eventIdentifier alone; the start in the ID only
            // matters for recurring events (the event may have been rescheduled since listing).
            return ResolvedOccurrence(event: first, isRecurring: false, isFirstOccurrence: true)
        }

        let window = OccurrenceMatcher.searchWindow(around: id.occurrenceStart)
        let predicate = store.predicateForEvents(
            withStart: window.start, end: window.end, calendars: first.calendar.map { [$0] }
        )
        let candidates = store.events(matching: predicate)
        let facts = candidates.map {
            OccurrenceCandidate(
                eventIdentifier: $0.eventIdentifier,
                calendarItemIdentifier: $0.calendarItemIdentifier,
                start: $0.startDate,
                occurrenceDate: $0.occurrenceDate
            )
        }
        let label = DateFormatting.dateTime(id.occurrenceStart)
        switch OccurrenceMatcher.match(id, seriesItemIdentifier: first.calendarItemIdentifier, candidates: facts) {
        case .found(let index):
            let event = candidates[index]
            let firstKey = EventOccurrenceID.seconds(first.occurrenceDate ?? first.startDate)
            let thisKey = EventOccurrenceID.seconds(event.occurrenceDate ?? event.startDate)
            return ResolvedOccurrence(event: event, isRecurring: true, isFirstOccurrence: firstKey == thisKey)
        case .notFound:
            throw CalendarError.occurrenceNotFound(start: label)
        case .ambiguous:
            throw CalendarError.ambiguousOccurrence(start: label)
        }
    }

    // MARK: - Writing

    func createEvent(_ request: CreateEventRequest) throws -> CalendarEvent {
        let event = EKEvent(eventStore: store)
        event.calendar = try writableCalendar(for: request.calendar)
        event.title = request.title
        event.isAllDay = request.timing.isAllDay
        event.startDate = request.timing.start
        event.endDate = request.timing.end
        event.location = request.location
        event.notes = request.notes
        event.url = request.url
        event.availability = Self.ekAvailability(request.availability)
        if let minutes = request.alertMinutes {
            event.addAlarm(EKAlarm(relativeOffset: TimeInterval(-minutes * 60)))
        }
        if let recurrence = request.recurrence {
            event.addRecurrenceRule(Self.ekRule(recurrence))
        }
        // Attendees are never added: EventKit cannot, and it would be a path to send data out.
        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            throw EventKitError.saveFailed(underlying: error)
        }
        return mapEvent(event)
    }

    func updateEvent(_ request: UpdateEventRequest, timeZone: TimeZone = .current) throws -> UpdateOutcome {
        let resolved = try resolveOccurrence(request.id)
        let event = resolved.event
        if let cal = event.calendar, !cal.allowsContentModifications {
            throw CalendarError.readOnlyCalendar(name: cal.title)
        }
        let original = EventTiming(start: event.startDate, end: event.endDate, isAllDay: event.isAllDay)

        // Validate everything before mutating the event object.
        var destination: EKCalendar? = nil
        if let selector = request.calendar {
            destination = try writableCalendar(for: selector)
        }
        var timing: EventTiming? = nil
        if request.changesTiming {
            timing = try EventTimingLogic.forUpdate(
                existing: original, start: request.start, end: request.end,
                isAllDay: request.isAllDay, calendar: EventTimingLogic.gregorian(timeZone)
            )
        }

        if let title = request.title { event.title = title }
        if let timing {
            event.isAllDay = timing.isAllDay
            event.startDate = timing.start
            event.endDate = timing.end
        }
        switch request.location {
        case .set(let v): event.location = v
        case .clear: event.location = nil
        case nil: break
        }
        switch request.notes {
        case .set(let v): event.notes = v
        case .clear: event.notes = nil
        case nil: break
        }
        switch request.url {
        case .set(let v): event.url = v
        case .clear: event.url = nil
        case nil: break
        }
        if let alert = request.alert {
            event.alarms?.forEach { event.removeAlarm($0) }
            if case .set(let minutes) = alert {
                event.addAlarm(EKAlarm(relativeOffset: TimeInterval(-minutes * 60)))
            }
        }
        if let destination { event.calendar = destination }
        if let availability = request.availability { event.availability = Self.ekAvailability(availability) }

        let span: EKSpan = resolved.isRecurring && request.span == .future ? .futureEvents : .thisEvent
        do {
            try store.save(event, span: span, commit: true)
        } catch {
            store.reset()
            throw EventKitError.saveFailed(underlying: error)
        }
        return UpdateOutcome(
            event: mapEvent(event),
            updatedFields: request.fieldNames,
            span: request.span,
            wasRecurring: resolved.isRecurring,
            originalStart: original.start,
            originalIsAllDay: original.isAllDay,
            wasFirstOccurrence: resolved.isFirstOccurrence
        )
    }

    func deleteEvent(_ request: DeleteEventRequest) throws -> DeleteOutcome {
        let resolved = try resolveOccurrence(request.id)
        let event = resolved.event
        if let cal = event.calendar, !cal.allowsContentModifications {
            throw CalendarError.readOnlyCalendar(name: cal.title)
        }
        let outcome = DeleteOutcome(
            title: event.title ?? "",
            calendarTitle: event.calendar?.title ?? "",
            span: request.span,
            wasRecurring: resolved.isRecurring,
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            wasFirstOccurrence: resolved.isFirstOccurrence
        )
        let span: EKSpan = resolved.isRecurring && request.span == .future ? .futureEvents : .thisEvent
        do {
            try store.remove(event, span: span, commit: true)
        } catch {
            store.reset()
            throw EventKitError.deleteFailed(underlying: error)
        }
        return outcome
    }

    // MARK: - Mapping

    private func mapEvent(_ e: EKEvent) -> CalendarEvent {
        let start: Date = e.startDate ?? Date(timeIntervalSince1970: 0)
        let notes = e.notes ?? ""
        return CalendarEvent(
            id: EventOccurrenceID.encode(eventIdentifier: e.eventIdentifier, start: e.startDate),
            title: e.title ?? "",
            calendarID: e.calendar?.calendarIdentifier ?? "",
            calendarTitle: e.calendar?.title ?? "",
            start: start,
            end: e.endDate ?? start,
            isAllDay: e.isAllDay,
            location: e.location,
            availability: Self.availabilityName(e.availability),
            isRecurring: e.hasRecurrenceRules || e.isDetached,
            isDetached: e.isDetached,
            hasNotes: !notes.isEmpty,
            hasAttendees: e.hasAttendees,
            hasAlerts: e.hasAlarms,
            organizerName: e.organizer.map { $0.name ?? Self.email($0.url) ?? "" },
            thirdParty: Self.thirdParty(e)
        )
    }

    private func mapEventDetail(_ e: EKEvent) -> CalendarEventDetail {
        let organizerURL = e.organizer?.url
        let attendees: [EventAttendee] = (e.attendees ?? []).map { a in
            EventAttendee(
                name: a.name,
                email: Self.email(a.url),
                status: Self.participantStatusName(a.participantStatus),
                isOrganizer: organizerURL != nil && a.url == organizerURL
            )
        }
        let organizer = e.organizer.map {
            EventAttendee(name: $0.name, email: Self.email($0.url), status: Self.participantStatusName($0.participantStatus), isOrganizer: true)
        }
        let alerts: [EventAlert] = (e.alarms ?? []).map { alarm in
            if let absolute = alarm.absoluteDate {
                return EventAlert(description: "at \(DateFormatting.dateTime(absolute))")
            }
            return EventAlert(description: CalendarFormatter.alertDescription(minutesBefore: Int((-alarm.relativeOffset / 60).rounded())))
        }
        let recurrence = e.recurrenceRules?.map { Self.summary($0).describe() }.joined(separator: "; ")
        return CalendarEventDetail(
            summary: mapEvent(e),
            notes: e.notes,
            url: e.url?.absoluteString,
            recurrenceDescription: (recurrence?.isEmpty ?? true) ? nil : recurrence,
            occurrenceDate: e.occurrenceDate,
            attendees: attendees,
            alerts: alerts,
            isReadOnlyCalendar: e.calendar.map { !$0.allowsContentModifications } ?? false,
            creationDate: e.creationDate,
            lastModifiedDate: e.lastModifiedDate,
            organizer: organizer,
            organizerIsCurrentUser: e.organizer?.isCurrentUser ?? false,
            timeZone: e.timeZone?.identifier
        )
    }

    private static func thirdParty(_ e: EKEvent) -> ThirdPartySource {
        var source: ThirdPartySource = []
        if let organizer = e.organizer, !organizer.isCurrentUser { source.insert(.invitation) }
        if let cal = e.calendar {
            if !cal.allowsContentModifications { source.insert(.readOnlyCalendar) }
            if cal.type == .subscription { source.insert(.subscribedCalendar) }
        }
        return source
    }

    private static func email(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        let address = String(url.absoluteString.dropFirst("mailto:".count))
        return address.removingPercentEncoding ?? address
    }

    // MARK: - Recurrence mapping

    static func ekRule(_ spec: RecurrenceSpec) -> EKRecurrenceRule {
        let frequency: EKRecurrenceFrequency
        switch spec.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        }
        let end: EKRecurrenceEnd?
        switch spec.end {
        case .never: end = nil
        case .until(let date): end = EKRecurrenceEnd(end: date)
        case .count(let count): end = EKRecurrenceEnd(occurrenceCount: count)
        }
        let days = spec.daysOfWeek.compactMap { EKWeekday(rawValue: $0.gregorianNumber).map { EKRecurrenceDayOfWeek($0) } }
        return EKRecurrenceRule(
            recurrenceWith: frequency,
            interval: spec.interval,
            daysOfTheWeek: days.isEmpty ? nil : days,
            daysOfTheMonth: nil,
            monthsOfTheYear: nil,
            weeksOfTheYear: nil,
            daysOfTheYear: nil,
            setPositions: nil,
            end: end
        )
    }

    static func summary(_ rule: EKRecurrenceRule) -> RecurrenceSummary {
        let frequency: RecurrenceFrequency?
        switch rule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        @unknown default: frequency = nil
        }
        var end = RecurrenceEnd.never
        if let e = rule.recurrenceEnd {
            if let date = e.endDate { end = .until(date) }
            else if e.occurrenceCount > 0 { end = .count(e.occurrenceCount) }
        }
        return RecurrenceSummary(
            frequency: frequency,
            interval: rule.interval,
            daysOfWeek: (rule.daysOfTheWeek ?? []).compactMap { d in
                RecurrenceWeekday(gregorianNumber: d.dayOfTheWeek.rawValue).map { .init(day: $0, weekNumber: d.weekNumber) }
            },
            daysOfMonth: (rule.daysOfTheMonth ?? []).map(\.intValue),
            monthsOfYear: (rule.monthsOfTheYear ?? []).map(\.intValue),
            setPositions: (rule.setPositions ?? []).map(\.intValue),
            end: end
        )
    }

    // MARK: - Enum names

    static func ekAvailability(_ a: EventAvailability) -> EKEventAvailability {
        switch a {
        case .busy: return .busy
        case .free: return .free
        case .tentative: return .tentative
        case .unavailable: return .unavailable
        }
    }

    static func availabilityName(_ availability: EKEventAvailability) -> String {
        switch availability {
        case .busy: return "busy"
        case .free: return "free"
        case .tentative: return "tentative"
        case .unavailable: return "unavailable"
        case .notSupported: return "busy"
        @unknown default: return "busy"
        }
    }

    static func participantStatusName(_ status: EKParticipantStatus) -> String {
        switch status {
        case .accepted: return "accepted"
        case .declined: return "declined"
        case .tentative: return "tentative"
        case .pending: return "pending"
        case .delegated: return "delegated"
        case .completed: return "completed"
        case .inProcess: return "in-process"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }

    static func calendarTypeName(_ type: EKCalendarType) -> String {
        switch type {
        case .local: return "local"
        case .calDAV: return "calDAV"
        case .exchange: return "exchange"
        case .subscription: return "subscription"
        case .birthday: return "birthday"
        @unknown default: return "unknown"
        }
    }

    /// `#RRGGBB` in sRGB, or nil if the colour cannot be converted.
    static func hexColor(_ color: CGColor) -> String? {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
              let c = converted.components, c.count >= 3 else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c[0]), byte(c[1]), byte(c[2]))
    }
}
