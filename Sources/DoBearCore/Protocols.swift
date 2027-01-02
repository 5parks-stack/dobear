import Foundation

// Interfaces between modules. Implementations live in DoBearIntegrations / DoBearFocus / DoBearAI.
// The app target wires them together; core logic never imports EventKit/AppKit.

public enum AccessState: String, Sendable { case notDetermined, granted, denied }

/// Apple Calendar via EventKit. Reads every calendar added to macOS; writes only to the "DoBear" calendar.
public protocol CalendarService: AnyObject, Sendable {
    func calendarAccess() -> AccessState
    func requestCalendarAccess() async -> Bool
    func calendars() -> [CalendarInfo]
    /// Creates the "DoBear" calendar if missing; returns its identifier.
    func ensureDoBearCalendar(existingId: String?) throws -> String
    func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent]
    /// Creates or updates the mirror event for a block; returns the event identifier.
    func upsertMirror(of block: Block, calendarId: String) throws -> String
    func deleteMirror(eventId: String) throws
    /// Current times of mirror events by event id (missing and all-day ones are left out). Default: none.
    func mirrorTimes(eventIds: [String]) -> [String: MirrorTime]
    /// Writes a new event (see `EventCreation`); returns its occurrence id ("<calendarItemIdentifier>/<start>").
    /// Default (in `EventCreation.swift`): throws `EventDraftError.unsupported`.
    func createEvent(_ draft: EventDraft) throws -> String
    /// Rewrites the event occurrence `id` (as returned by `events`/`createEvent`) from `draft`; returns its new occurrence id.
    /// Recurring events change this occurrence only. Never touches block mirrors. Default: throws `.unsupported`.
    func updateEvent(id: String, draft: EventDraft) throws -> String
    /// Deletes the event occurrence `id` (this occurrence only for recurring events). Never touches block mirrors.
    func deleteEvent(id: String) throws
    /// Missing events are already undone. Verify the original calendar and marker before removal.
    func removeConfirmation(id: String, calendarId: String, marker: UUID) throws
    /// Called when the system calendar database changes.
    func onChange(_ handler: @escaping @Sendable () -> Void)
}

/// Apple Reminders two-way sync.
public protocol RemindersService: AnyObject, Sendable {
    func remindersAccess() -> AccessState
    func requestRemindersAccess() async -> Bool
    func lists() -> [CalendarInfo]
    /// Pulls reminders and merges into tasks (create/update/complete), and pushes DoBear tasks without reminderId.
    /// Returns the merged task list (caller persists it).
    func sync(tasks: [TaskItem], listId: String?) async throws -> [TaskItem]
    func sync(tasks: [TaskItem], listId: String?, review: SyncDeletionReview) async throws
        -> (tasks: [TaskItem], review: SyncDeletionReview)
    /// The user's default Reminders list (whatever its name or language), if access is granted.
    func defaultListId() -> String?
    /// Called when the reminders database changes (EKEventStoreChanged). Default: never.
    func onChange(_ handler: @escaping @Sendable () -> Void)
}

public extension RemindersService {
    func defaultListId() -> String? { nil }
}

/// One call to a language model. Implemented per provider in DoBearAI.
public protocol AIProvider: Sendable {
    var kind: AIProviderKind { get }
    /// Whether the provider is installed / signed in / reachable.
    func status() async -> ProviderStatus
    /// Sends exactly `prompt` (already filtered by the Context Gateway) and returns the model's text.
    func complete(system: String, prompt: String) async throws -> String
}

public struct ProviderStatus: Sendable, Hashable {
    public var available: Bool
    public var detail: String   // e.g. "Signed in", "Signed in with ChatGPT", "LM Studio server not running"
    public init(available: Bool, detail: String) { self.available = available; self.detail = detail }
}
