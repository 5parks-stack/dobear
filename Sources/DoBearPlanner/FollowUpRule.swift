import DoBearCore
import Foundation

/// "Any follow-ups?" after a calendar event: which event to ask about, once, and how the tasks typed there are linked.
/// Plain rules on the stored data; it never touches the calendar.
public enum FollowUpRule {
    /// How long after its end an event is still asked about. Later than this (a closed lid, a busy afternoon) it is let go.
    public static let window: TimeInterval = 2 * 3600
    /// Closed events are remembered this long, well past the window.
    static let memory: TimeInterval = 7 * 86400
    static let heading = "Follow-ups"

    /// True while `event` may be asked about: its calendar is switched on, it ended within the window and nobody closed it.
    public static func asks(about event: ExternalEvent, data: AppData, now: Date) -> Bool {
        let s = data.settings
        guard s.asksFollowUps(event.calendarId), s.isCalendarVisible(event.calendarId),
              !event.isAllDay, event.declinedOrCancelled != true, !isOwn(event, settings: s),
              event.end > event.start, event.end.timeIntervalSince(event.start) < 86400,
              event.end <= now, now.timeIntervalSince(event.end) < window
        else { return false }
        return data.followUpsClosed?[event.id] == nil
    }

    /// The one event to ask about now: the latest to end. nil while a focus session runs.
    public static func next(events: [ExternalEvent], data: AppData, now: Date, focusing: Bool) -> ExternalEvent? {
        guard !focusing, data.settings.followUpCalendars?.isEmpty == false else { return nil }
        return events.filter { asks(about: $0, data: data, now: now) }
            .max { ($0.end, $0.start, $0.id) < ($1.end, $1.start, $1.id) }
    }

    /// Closes the question for `event` and for every event that ended no later, so older ones never queue up behind it.
    public static func close(_ event: ExternalEvent, events: [ExternalEvent], in data: inout AppData, now: Date) {
        var closed = (data.followUpsClosed ?? [:]).filter { now.timeIntervalSince($0.value) < memory }
        for e in events where e.end <= event.end && asks(about: e, data: data, now: now) { closed[e.id] = e.end }
        closed[event.id] = event.end
        data.followUpsClosed = closed
    }

    /// Adds one typed line as a task and links it to the event through the event's "Follow-ups" note (Note → event and
    /// Note → task). Dates in the text work as they do in Tasks. A private event's title isn't copied, and its
    /// tasks are private, so neither reaches the AI.
    @discardableResult
    public static func add(_ text: String, to event: ExternalEvent, in data: inout AppData, now: Date,
                           calendar: Calendar = AppCalendar.current) -> UUID? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let p = QuickCaptureParser.parse(words, goals: data.goals, now: now, calendar: calendar)
        let hidden = event.isPrivate || data.settings.ai.privateCalendarIds.contains(event.calendarId)
        let task = TaskItem(title: p.title.isEmpty ? words : p.title, goalId: p.goalID, estimateMinutes: p.durationMinutes ?? 30,
                            dueDate: p.dueDate ?? p.date, isPrivate: hidden, now: now)
        data.tasks.append(task)
        if let i = data.noteList.firstIndex(where: {
            !$0.isDeleted && $0.links.contains(.event(event.id)) && $0.text.hasPrefix(heading)
        }) {
            data.noteList[i].links.append(.task(task.id))
            data.noteList[i].updatedAt = now
        } else {
            let title = event.title.split(whereSeparator: \.isNewline).joined(separator: " ")
            var note = Note(text: hidden || title.isEmpty ? heading : heading + ": " + title,
                            subjectTitle: hidden ? nil : event.title, now: now)
            note.links = [.event(event.id), .task(task.id)]
            data.noteList.append(note)
        }
        return task.id
    }

    /// DoBear's own calendar and block copies. A personal calendar chosen for blocks still holds the user's own events.
    private static func isOwn(_ event: ExternalEvent, settings: AppSettings) -> Bool {
        if event.isBlockMirror(mirrorEventIds: []) { return true }
        return event.calendarTitle == Defaults.calendarName
            && (settings.doBearCalendarId == nil || settings.doBearCalendarId == event.calendarId)
    }
}
