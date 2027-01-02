import Foundation

/// A new calendar event from the "New event" sheet.
public struct EventDraft: Hashable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var calendarId: String
    public var location: String?
    public var notes: String?
    public var confirmationMarker: UUID?
    public init(title: String, start: Date, end: Date, isAllDay: Bool = false, calendarId: String, location: String? = nil, notes: String? = nil) {
        self.title = title; self.start = start; self.end = end; self.isAllDay = isAllDay
        self.calendarId = calendarId; self.location = location; self.notes = notes
    }
}

public enum EventDraftError: LocalizedError, Equatable {
    case emptyTitle, invalidRange, noCalendar, noAccess, unsupported, readOnly
    public var errorDescription: String? {
        switch self {
        case .emptyTitle: "Add a title."
        case .invalidRange: "The event ends before it starts."
        case .noCalendar: "Choose a calendar you can write to."
        case .noAccess: "DoBear doesn’t have Calendar access."
        case .unsupported: "Calendar isn’t available right now."
        case .readOnly: "Read-only calendar."
        }
    }
}

public extension CalendarService {
    /// Default for services that can't write events (tests, previews).
    func createEvent(_ draft: EventDraft) throws -> String { throw EventDraftError.unsupported }
    func updateEvent(id: String, draft: EventDraft) throws -> String { throw EventDraftError.unsupported }
    func removeConfirmation(id: String, calendarId: String, marker: UUID) throws { throw EventDraftError.unsupported }
    func deleteEvent(id: String) throws { throw EventDraftError.unsupported }
}

public extension ExternalEvent {
    /// Marker URL DoBear puts on events the user creates in the DoBear calendar, so they are told apart from block mirrors.
    static func userEventMarker(_ id: UUID = UUID()) -> URL { URL(string: "dobear://event/\(id.uuidString)")! }
    /// A user-created event (not a block mirror) in the DoBear calendar.
    var isDoBearUserEvent: Bool { ProductMigration.recognizes(url?.scheme) && url?.host == "event" }
    /// A block's mirror event in the DoBear calendar (never edited or deleted as an event).
    var isBlockMirror: Bool { ProductMigration.recognizes(url?.scheme) && url?.host == "block" }
    /// A block mirror: marked `dobear://block/<id>`, or its eventIdentifier is some block's `calendarEventId`.
    func isBlockMirror(mirrorEventIds: Set<String>) -> Bool {
        isBlockMirror || eventIdentifier.map(mirrorEventIds.contains) == true
    }
}

public extension ExternalEvent {
    /// True when the event overlaps the day starting at `dayStart` (multi-day all-day events cover each of their days).
    func covers(day dayStart: Date, calendar: Calendar = AppCalendar.current) -> Bool {
        let s = calendar.startOfDay(for: dayStart)
        let e = calendar.date(byAdding: .day, value: 1, to: s)!
        return start < e && end > s
    }
}

public extension Array where Element == ExternalEvent {
    /// All-day events covering `day`, by title.
    func allDay(on day: Date, calendar: Calendar = AppCalendar.current) -> [ExternalEvent] {
        filter { $0.isAllDay && $0.covers(day: day, calendar: calendar) }
            .sorted { ($0.title, $0.id) < ($1.title, $1.id) }
    }

    /// Drops block mirrors only; every other event (including ones made in Calendar.app inside the DoBear calendar) stays.
    func hidingBlockMirrors(_ mirrorEventIds: Set<String>) -> [ExternalEvent] {
        filter { !$0.isBlockMirror(mirrorEventIds: mirrorEventIds) }
    }
}

public extension Collection where Element == Block {
    /// Event identifiers of every block's mirror (deleted blocks too, so a mirror awaiting removal never shows as an event).
    var mirrorEventIds: Set<String> { Set(compactMap(\.calendarEventId)) }
}

/// The deterministic parts of creating an event: validation, all-day normalisation, the default calendar,
/// and the row inserted into the visible events right away (before EventKit's change notification arrives).
public enum EventCreation {
    /// Trims text and snaps all-day events to whole days (end is exclusive, at least one day).
    public static func normalized(_ draft: EventDraft, calendar: Calendar = AppCalendar.current) throws -> EventDraft {
        var d = draft
        d.title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !d.title.isEmpty else { throw EventDraftError.emptyTitle }
        guard !d.calendarId.isEmpty else { throw EventDraftError.noCalendar }
        d.location = d.location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        d.notes = d.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if d.isAllDay {
            let s = calendar.startOfDay(for: d.start)
            let lastDay = max(s, calendar.startOfDay(for: d.end))
            d.start = s
            d.end = calendar.date(byAdding: .day, value: 1, to: lastDay)!
        } else if d.end <= d.start {
            throw EventDraftError.invalidRange
        }
        return d
    }

    /// The calendar the sheet starts on: the DoBear calendar when writable, else the first writable one.
    public static func defaultCalendarId(_ calendars: [CalendarInfo], doBearId: String?) -> String? {
        let writable = calendars.filter(\.isWritable)
        return writable.first { $0.id == doBearId }?.id ?? writable.first { $0.title == "DoBear" }?.id ?? writable.first { $0.title == ProductMigration.previous }?.id ?? writable.first?.id
    }

    /// Validates, writes through the service, and returns the event to show immediately.
    public static func create(_ draft: EventDraft, service: CalendarService, calendars: [CalendarInfo], calendar: Calendar = AppCalendar.current) throws -> ExternalEvent {
        guard service.calendarAccess() == .granted else { throw EventDraftError.noAccess }
        let d = try normalized(draft, calendar: calendar)
        guard let info = calendars.first(where: { $0.id == d.calendarId }), info.isWritable else { throw EventDraftError.noCalendar }
        let id = try service.createEvent(d)
        return ExternalEvent(id: id, calendarId: d.calendarId, calendarTitle: info.title, title: d.title, start: d.start, end: d.end,
                             isAllDay: d.isAllDay, isPrivate: false, location: d.location, notes: d.notes, isEditable: true)
    }
}

public extension EventCreation {
    /// The draft the edit sheet starts from. All-day events show their last day, whether they end
    /// at its last second, as EventKit has it, or at the midnight after.
    static func draft(from event: ExternalEvent, calendar: Calendar = AppCalendar.current) -> EventDraft {
        var end = event.end
        if event.isAllDay {
            end = max(calendar.startOfDay(for: event.start), calendar.startOfDay(for: event.end.addingTimeInterval(-1)))
        }
        return EventDraft(title: event.title, start: event.start, end: end, isAllDay: event.isAllDay, calendarId: event.calendarId,
                          location: event.location, notes: event.notes)
    }

    /// Validates and rewrites `original` from `draft`; returns the updated event to show immediately.
    static func update(_ original: ExternalEvent, with draft: EventDraft, service: CalendarService, calendars: [CalendarInfo],
                       calendar: Calendar = AppCalendar.current) throws -> ExternalEvent {
        guard service.calendarAccess() == .granted else { throw EventDraftError.noAccess }
        guard original.isEditable, !original.isBlockMirror,
              calendars.first(where: { $0.id == original.calendarId })?.isWritable == true else { throw EventDraftError.readOnly }
        let d = try normalized(draft, calendar: calendar)
        guard let info = calendars.first(where: { $0.id == d.calendarId }), info.isWritable else { throw EventDraftError.noCalendar }
        let id = try service.updateEvent(id: original.id, draft: d)
        var e = original
        e.id = id; e.calendarId = d.calendarId; e.calendarTitle = info.title; e.title = d.title
        e.start = d.start; e.end = d.end; e.isAllDay = d.isAllDay; e.location = d.location; e.notes = d.notes
        return e
    }

    /// Moves or resizes `event` (drag on the calendar grid): same fields, new times. All-day events are not retimed.
    static func retime(_ event: ExternalEvent, start: Date, end: Date, service: CalendarService, calendars: [CalendarInfo],
                       calendar: Calendar = AppCalendar.current) throws -> ExternalEvent {
        guard !event.isAllDay else { throw EventDraftError.readOnly }
        var d = draft(from: event, calendar: calendar)
        d.start = start; d.end = end
        return try update(event, with: d, service: service, calendars: calendars, calendar: calendar)
    }

    /// Deletes `event` (this occurrence only) when its calendar is writable.
    static func delete(_ event: ExternalEvent, service: CalendarService) throws {
        guard service.calendarAccess() == .granted else { throw EventDraftError.noAccess }
        guard event.isEditable, !event.isBlockMirror else { throw EventDraftError.readOnly }
        try service.deleteEvent(id: event.id)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
