struct CalendarInfo: Sendable, Equatable {
    let id: String
    let title: String
    let color: String?
    let type: String
    let sourceName: String
    let isReadOnly: Bool
    let isSubscribed: Bool
}
