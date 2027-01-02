import Foundation

/// Tentative holds: keep a slot while you check it with someone. Nothing is ever sent automatically; the Copy text is
/// for the user to paste. A hold is busy time the planner leaves alone until it's confirmed as an event or released.
public enum HoldRules {
    /// A new hold for `interval`. Pinned so replanning never moves it.
    public static func make(_ interval: DateInterval, note: String? = nil, now: Date = Date()) -> Block {
        var b = Block(title: title(note: note), kind: .hold, start: interval.start, end: interval.end, isPinned: true, now: now)
        b.holdNote = clean(note)
        return b
    }

    /// "Hold" or "Hold: Call with Theo" (the tile and the Apple Calendar copy use the same text).
    public static func title(note: String?) -> String {
        clean(note).map { "Hold: " + $0 } ?? "Hold"
    }

    /// The event title when a hold is confirmed: the note, or "Event" when there's none.
    public static func eventTitle(_ b: Block) -> String { clean(b.holdNote) ?? "Event" }

    /// "Does Tuesday 23 December from 2:00 to 3:30 PM GMT work for you?" in the user's time format and time zone.
    public static func message(start: Date, end: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        let day = f.string(from: start)
        let zone = calendar.timeZone.abbreviation(for: start) ?? calendar.timeZone.identifier
        let range = TimeFormat.range(start, end, calendar: calendar).replacingOccurrences(of: " – ", with: " to ").replacingOccurrences(of: "–", with: " to ")
        return "Does \(day) from \(range) \(zone) work for you?"
    }

    /// When to ask "still holding this?": a day after it was made, or two hours before it starts if that's sooner,
    /// but never within the first hour, never after it has started, and only once.
    public static func reminderDue(_ b: Block, now: Date) -> Bool {
        guard b.kind == .hold, !b.isDeleted, b.holdRemindedAt == nil, now < b.start else { return false }
        let at = max(b.createdAt.addingTimeInterval(3600), min(b.createdAt.addingTimeInterval(86_400), b.start.addingTimeInterval(-7200)))
        return now >= at
    }

    /// Where a confirmed hold's event goes: the DoBear calendar, where all of DoBear's work lives (it stays there as
    /// an ordinary event, not a block copy). Only if that calendar can't be written to does it fall back.
    public static func eventCalendarId(_ calendars: [CalendarInfo], doBearId: String?) -> String? {
        EventCreation.defaultCalendarId(calendars, doBearId: doBearId)
    }

    private static func clean(_ s: String?) -> String? {
        let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

/// In-memory companion to the block change. A failed Calendar operation leaves both stacks untouched.
struct HoldConfirmation {
    let service: CalendarService
    let draft: EventDraft
    let marker: UUID
    var eventId: String

    func remove() throws {
        try service.removeConfirmation(id: eventId, calendarId: draft.calendarId, marker: marker)
    }

    mutating func recreate() throws {
        eventId = try service.createEvent(draft)
    }
}

extension DataStore {
    @discardableResult
    public func confirmHold(_ id: UUID, service: CalendarService, calendars: [CalendarInfo],
                            calendar: Calendar = AppCalendar.current, now: Date = Date()) throws -> ExternalEvent {
        guard safeMode == nil, let hold = block(id), hold.kind == .hold, !hold.isDeleted,
              let destination = settings.doBearCalendarId else { throw EventDraftError.noCalendar }
        var draft = EventDraft(title: HoldRules.eventTitle(hold), start: hold.start, end: hold.end, calendarId: destination)
        let marker = UUID()
        draft.confirmationMarker = marker
        draft = try EventCreation.normalized(draft, calendar: calendar)
        let event = try EventCreation.create(draft, service: service, calendars: calendars, calendar: calendar)
        let link = HoldConfirmation(service: service, draft: draft, marker: marker, eventId: event.id)
        mutate(undoable: true, confirmation: link) { data in
            guard let index = data.blocks.firstIndex(where: { $0.id == id }) else { return }
            data.blocks[index].deletedAt = now
            data.blocks[index].updatedAt = now
            data.blocks[index].calendarEventId = nil
        }
        return event
    }
}
