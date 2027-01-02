import AppKit
import EventKit
import DoBearCore

private func access(_ type: EKEntityType) -> AccessState {
    switch EKEventStore.authorizationStatus(for: type) {
    case .fullAccess: return .granted
    case .notDetermined: return .notDetermined
    default: return .denied
    }
}

private func info(_ calendar: EKCalendar) -> CalendarInfo {
    let color = NSColor(cgColor: calendar.cgColor)?.usingColorSpace(.sRGB) ?? .gray
    return CalendarInfo(id: calendar.calendarIdentifier, title: calendar.title, sourceTitle: calendar.source.title,
                        colorHex: String(format: "#%02X%02X%02X", Int(color.redComponent*255), Int(color.greenComponent*255), Int(color.blueComponent*255)),
                        isWritable: calendar.allowsContentModifications)
}

private enum IntegrationError: LocalizedError {
    case unavailable, noAccess, noWritableSource, invalidMirror, syncInProgress
    var errorDescription: String? {
        switch self {
        case .noAccess: "Allow Calendar access in System Settings › Privacy & Security › Calendars."
        case .noWritableSource: "Couldn’t create the DoBear calendar in any of your accounts. Choose an existing calendar for focus blocks instead."
        case .invalidMirror: "That block has an invalid time range."
        case .syncInProgress: "A sync is already running."
        case .unavailable: "Calendar isn’t available right now."
        }
    }
}

public final class EventKitCalendarService: CalendarService, @unchecked Sendable {
    private var current = EKEventStore()
    /// A connection opened before macOS gave permission keeps seeing no accounts, even once it has. The first use after
    /// a yes, from here or from System Settings, opens a new one.
    private var openedWithoutAccess = access(.event) != .granted
    private var handler: (@Sendable () -> Void)?
    private let queue = DispatchQueue(label: "DoBear.calendar")
    /// Only on `queue`.
    private var store: EKEventStore {
        if openedWithoutAccess, calendarAccess() == .granted {
            openedWithoutAccess = false
            current = EKEventStore()
            observe()
        }
        return current
    }
    private var ownedId: String?
    private var observer: NSObjectProtocol?
    private let savedCalendarId: String?
    public init(savedCalendarId: String? = nil) { self.savedCalendarId = savedCalendarId }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    public func calendarAccess() -> AccessState { access(.event) }
    public func requestCalendarAccess() async -> Bool {
        do {
            guard try await queue.sync(execute: { store }).requestFullAccessToEvents() else { return false }
        }
        catch {
            Log.sync.error("Requesting Calendar access failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        // The accounts can take a moment to arrive after the first yes.
        for _ in 0..<15 where queue.sync(execute: { store.sources.isEmpty }) { try? await Task.sleep(for: .milliseconds(200)) }
        return true
    }
    public func calendars() -> [CalendarInfo] {
        queue.sync { calendarAccess() == .granted ? store.calendars(for: .event).map(info) : [] }
    }
    private func hasMarkers(_ calendar: EKCalendar) -> Bool {
        let span: TimeInterval = 720 * 86400
        let predicate = store.predicateForEvents(withStart: Date().addingTimeInterval(-span),
                                                end: Date().addingTimeInterval(span), calendars: [calendar])
        return store.events(matching: predicate).contains { event in
            guard let url = event.url, ProductMigration.recognizes(url.scheme),
                  url.host == "block" || url.host == "event" else { return false }
            return UUID(uuidString: url.lastPathComponent) != nil
        }
    }

    public func ensureDoBearCalendar(existingId: String?) throws -> String {
        try queue.sync {
            guard calendarAccess() == .granted else { throw IntegrationError.noAccess }
            store.refreshSourcesIfNecessary()
            let calendars = store.calendars(for: .event)
            if let calendar = calendars.first(where: { $0.calendarIdentifier == (existingId ?? ownedId) && $0.allowsContentModifications })
                ?? calendars.first(where: { $0.title == Defaults.calendarName && $0.allowsContentModifications })
                ?? calendars.first(where: { $0.title == ProductMigration.previous && $0.allowsContentModifications && hasMarkers($0) }) {
                ownedId = calendar.calendarIdentifier
                // A picker selection is not evidence that a calendar belonged to the previous installation.
                let key = "dobear.calendarTitleMigrated"
                if !UserDefaults.standard.bool(forKey: key),
                   ProductMigration.renameCalendar(title: calendar.title, id: calendar.calendarIdentifier,
                                                   saved: savedCalendarId, marked: hasMarkers(calendar)) {
                    calendar.title = Defaults.calendarName
                    do {
                        try store.saveCalendar(calendar, commit: true)
                        UserDefaults.standard.set(true, forKey: key)
                    }
                    catch {
                        calendar.title = ProductMigration.previous
                        Log.sync.error("Calendar rename failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
                return calendar.calendarIdentifier
            }
            // Prefer iCloud, then the account holding the default calendar (e.g. Google/Exchange), then On My Mac, then any CalDAV/Exchange account.
            var sources = store.sources.filter { $0.title.localizedCaseInsensitiveContains("iCloud") }
            if let def = store.defaultCalendarForNewEvents?.source { sources.append(def) }
            sources += store.sources.filter { $0.sourceType == .local }
            sources += store.sources.filter { [.calDAV, .exchange].contains($0.sourceType) }
            var seen = Set<String>()
            for source in sources where seen.insert(source.sourceIdentifier).inserted {
                let calendar = EKCalendar(for: .event, eventStore: store)
                calendar.source = source
                calendar.title = Defaults.calendarName
                if Log.attempt("Creating DoBear calendar", Log.sync, {
                    try store.saveCalendar(calendar, commit: true)
                    return true
                }) == true {
                    ownedId = calendar.calendarIdentifier
                    return calendar.calendarIdentifier
                }
            }
            // A personal calendar is only used when the person picks it.
            throw IntegrationError.noWritableSource
        }
    }

    public func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] {
        queue.sync {
            guard calendarAccess() == .granted else { return [] }
            let isOwned = { (c: EKCalendar) in c.calendarIdentifier == self.ownedId || (self.ownedId == nil && c.title == "DoBear") }
            // The DoBear calendar is read too. Block mirrors are dropped by URL here; mirrors matched by
            // eventIdentifier are dropped by the caller (`hidingBlockMirrors`), which knows the blocks.
            let calendars = store.calendars(for: .event).filter {
                isOwned($0) || calendarIds?.isEmpty != false || calendarIds!.contains($0.calendarIdentifier)
            }
            guard !calendars.isEmpty else { return [] }
            let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: calendars)
            return store.events(matching: predicate).filter { !Self.isBlockMirror($0) }.map { e in
                let id = e.calendar.calendarIdentifier
                var item = ExternalEvent(id: "\(e.calendarItemIdentifier)/\(e.startDate.timeIntervalSince1970)", calendarId: id,
                                     calendarTitle: e.calendar.title, title: e.title ?? "", start: e.startDate, end: e.endDate,
                                     isAllDay: e.isAllDay, isPrivate: privateCalendarIds.contains(id),
                                     location: e.location.flatMap { $0.isEmpty ? nil : $0 }, url: e.url,
                                     notes: e.notes.flatMap { $0.isEmpty ? nil : $0 },
                                     isEditable: e.calendar.allowsContentModifications && !Self.isBlockMirror(e),
                                     eventIdentifier: e.eventIdentifier)
                item.available = e.availability == .free
                item.declinedOrCancelled = e.status == .canceled
                    || (e.hasAttendees && e.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } == true)
                item.busyAllDay = e.isAllDay && (e.availability == .busy || e.availability == .tentative || e.availability == .unavailable)
                return item
            }
        }
    }

    static func findMirror<Event>(of block: Block, existing: Event?, matches: (Event) -> Bool,
                                  fetch: (DateInterval) -> [Event]) -> Event? {
        if let existing, matches(existing) { return existing }
        // A full sync can change an event's id while the block moves, which leaves the old event outside the new time.
        // Only a lost link looks further, within EventKit's four-year limit.
        let radius: TimeInterval = 720 * 86400
        let span = block.calendarEventId == nil ? DateInterval(start: block.start, end: block.end)
            : DateInterval(start: block.start - radius, end: block.start + radius)
        return fetch(span).first(where: matches)
    }

    public func upsertMirror(of block: Block, calendarId: String) throws -> String {
        try queue.sync {
            guard calendarAccess() == .granted, let calendar = store.calendar(withIdentifier: calendarId),
                  calendarId == ownedId || calendar.title == "DoBear", calendar.allowsContentModifications,
                  block.end > block.start else { throw IntegrationError.unavailable }
            let marker = URL(string: "dobear://block/\(block.id.uuidString)")!
            let existing = block.calendarEventId.flatMap(store.event(withIdentifier:))
            let event = Self.findMirror(of: block, existing: existing, matches: {
                $0.calendar.calendarIdentifier == calendarId && ProductMigration.matchesBlock($0.url, id: block.id)
            }, fetch: { span in
                store.events(matching: store.predicateForEvents(withStart: span.start, end: span.end, calendars: [calendar]))
            }) ?? EKEvent(eventStore: store)
            event.calendar = calendar
            event.url = marker
            event.title = block.title
            // Made all day in Calendar, it would stay on its day whatever the block's time.
            event.isAllDay = false
            event.startDate = block.start
            event.endDate = block.end
            try store.save(event, span: .thisEvent)
            return event.eventIdentifier
        }
    }

    public func deleteMirror(eventId: String) throws {
        try queue.sync {
            guard calendarAccess() == .granted else { throw IntegrationError.noAccess }
            guard let event = store.event(withIdentifier: eventId) else { return }
            guard event.calendar.calendarIdentifier == ownedId || event.calendar.title == "DoBear",
                  let url = event.url, ProductMigration.recognizes(url.scheme), url.host == "block", UUID(uuidString: url.lastPathComponent) != nil
            else { throw IntegrationError.invalidMirror }
            try store.remove(event, span: .thisEvent)
        }
    }

    public func createEvent(_ draft: EventDraft) throws -> String {
        try queue.sync {
            guard calendarAccess() == .granted else { throw IntegrationError.noAccess }
            guard let calendar = store.calendar(withIdentifier: draft.calendarId), calendar.allowsContentModifications else {
                throw IntegrationError.unavailable
            }
            guard draft.end > draft.start else { throw IntegrationError.invalidMirror }
            let event = EKEvent(eventStore: store)
            event.calendar = calendar
            event.title = draft.title
            Self.setTimes(of: event, to: draft)
            event.location = draft.location
            event.notes = draft.notes
            if let marker = draft.confirmationMarker {
                guard draft.calendarId == ownedId else { throw EventDraftError.noCalendar }
                event.url = ExternalEvent.userEventMarker(marker)
            } else if calendar.calendarIdentifier == ownedId || calendar.title == "DoBear" {
                event.url = ExternalEvent.userEventMarker()
            }
            try store.save(event, span: .thisEvent, commit: true)
            return "\(event.calendarItemIdentifier)/\(event.startDate.timeIntervalSince1970)"
        }
    }

    public func removeConfirmation(id: String, calendarId: String, marker: UUID) throws {
        try queue.sync {
            guard calendarAccess() == .granted else { throw EventDraftError.noAccess }
            guard let slash = id.lastIndex(of: "/") else { throw EventDraftError.unsupported }
            // Look up the stable item, even if the user changed its time.
            guard let event = store.calendarItem(withIdentifier: String(id[..<slash])) as? EKEvent else { return }
            guard calendarId == ownedId, event.calendar.calendarIdentifier == calendarId,
                  event.url == ExternalEvent.userEventMarker(marker), !event.hasRecurrenceRules,
                  event.calendar.allowsContentModifications else { throw EventDraftError.readOnly }
            try store.remove(event, span: .thisEvent, commit: true)
        }
    }

    /// EventKit counts the day an all-day event ends on, so midnight after the last day would add one. Whether it is all
    /// day comes first: while it is, EventKit rounds every time it is given to whole days.
    public static func setTimes(of event: EKEvent, to draft: EventDraft) {
        event.isAllDay = draft.isAllDay
        event.startDate = draft.start
        event.endDate = draft.isAllDay ? max(draft.start, draft.end.addingTimeInterval(-1)) : draft.end
    }

    private static func isBlockMirror(_ e: EKEvent) -> Bool { ProductMigration.recognizes(e.url?.scheme) && e.url?.host == "block" }

    /// The occurrence behind an id from `events`/`createEvent` ("<calendarItemIdentifier>/<start epoch>").
    /// For a recurring event this is the single occurrence at that start, never the series master.
    private func occurrence(_ id: String) -> EKEvent? {
        guard let slash = id.lastIndex(of: "/"), let epoch = Double(id[id.index(after: slash)...]) else { return nil }
        let itemId = String(id[..<slash])
        let start = Date(timeIntervalSince1970: epoch)
        guard let item = store.calendarItem(withIdentifier: itemId) as? EKEvent else { return nil }
        if !item.hasRecurrenceRules, abs(item.startDate.timeIntervalSince(start)) < 1 { return item }
        let predicate = store.predicateForEvents(withStart: start.addingTimeInterval(-1), end: start.addingTimeInterval(86400),
                                                 calendars: [item.calendar])
        return store.events(matching: predicate).first {
            $0.calendarItemIdentifier == itemId && abs($0.startDate.timeIntervalSince(start)) < 1
        } ?? (item.hasRecurrenceRules ? nil : item)
    }

    public func updateEvent(id: String, draft: EventDraft) throws -> String {
        try queue.sync {
            guard calendarAccess() == .granted else { throw IntegrationError.noAccess }
            guard let event = occurrence(id), event.calendar.allowsContentModifications, !Self.isBlockMirror(event),
                  let target = store.calendar(withIdentifier: draft.calendarId), target.allowsContentModifications
            else { throw IntegrationError.unavailable }
            guard draft.end > draft.start else { throw IntegrationError.invalidMirror }
            let wasOwned = event.calendar.calendarIdentifier == ownedId || event.calendar.title == "DoBear"
            let toOwned = target.calendarIdentifier == ownedId || target.title == "DoBear"
            event.calendar = target
            event.title = draft.title
            Self.setTimes(of: event, to: draft)
            event.location = draft.location
            event.notes = draft.notes
            // Keep it visible as a user event in the DoBear calendar; drop the marker when it leaves.
            // Never overwrite a URL the user set in Calendar.app.
            if toOwned, event.url == nil { event.url = ExternalEvent.userEventMarker() }
            if wasOwned, !toOwned, ProductMigration.recognizes(event.url?.scheme), event.url?.host == "event" { event.url = nil }
            try store.save(event, span: .thisEvent, commit: true)
            return "\(event.calendarItemIdentifier)/\(event.startDate.timeIntervalSince1970)"
        }
    }

    public func deleteEvent(id: String) throws {
        try queue.sync {
            guard calendarAccess() == .granted else { throw IntegrationError.noAccess }
            guard let event = occurrence(id) else { return }  // already gone
            guard event.calendar.allowsContentModifications, !Self.isBlockMirror(event) else { throw IntegrationError.unavailable }
            try store.remove(event, span: .thisEvent, commit: true)
        }
    }

    public func mirrorTimes(eventIds: [String]) -> [String: MirrorTime] {
        queue.sync {
            guard calendarAccess() == .granted else { return [:] }
            var out: [String: MirrorTime] = [:]
            for id in eventIds {
                guard let e = store.event(withIdentifier: id), !e.isAllDay, let start = e.startDate, let end = e.endDate, end > start else { continue }
                out[id] = MirrorTime(DateInterval(start: start, end: end), modified: e.lastModifiedDate)
            }
            return out
        }
    }

    public func onChange(_ handler: @escaping @Sendable () -> Void) {
        queue.sync {
            self.handler = handler
            _ = store
            observe()
        }
    }
    private func observe() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        guard let handler else { return }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: current, queue: .main) { _ in handler() }
    }
}

public final class EventKitRemindersService: RemindersService, @unchecked Sendable {
    private var current = EKEventStore()
    /// A connection opened before macOS gave permission keeps seeing no accounts, even once it has. The first use after
    /// a yes, from here or from System Settings, opens a new one.
    private var openedWithoutAccess = access(.reminder) != .granted
    private var handler: (@Sendable () -> Void)?
    /// Only on `queue`.
    private var store: EKEventStore {
        if openedWithoutAccess, remindersAccess() == .granted {
            openedWithoutAccess = false
            current = EKEventStore()
            observe()
        }
        return current
    }
    private let queue = DispatchQueue(label: "DoBear.reminders")
    private var syncing = false
    private var deletionHistory = ReminderDeletionHistory()
    private var observer: NSObjectProtocol?
    public init() {}
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    public func onChange(_ handler: @escaping @Sendable () -> Void) {
        queue.sync {
            self.handler = handler
            _ = store
            observe()
        }
    }
    private func observe() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        guard let handler else { return }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: current, queue: .main) { _ in handler() }
    }
    public func remindersAccess() -> AccessState { access(.reminder) }
    public func requestRemindersAccess() async -> Bool {
        do {
            guard try await queue.sync(execute: { store }).requestFullAccessToReminders() else { return false }
        }
        catch {
            Log.sync.error("Requesting Reminders access failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        for _ in 0..<15 where queue.sync(execute: { store.calendars(for: .reminder).isEmpty }) { try? await Task.sleep(for: .milliseconds(200)) }
        return true
    }

    public func lists() -> [CalendarInfo] { queue.sync { remindersAccess() == .granted ? store.calendars(for: .reminder).map(info) : [] } }
    public func defaultListId() -> String? {
        queue.sync { remindersAccess() == .granted ? store.defaultCalendarForNewReminders()?.calendarIdentifier : nil }
    }

    public func sync(tasks: [TaskItem], listId: String?) async throws -> [TaskItem] {
        try await sync(tasks: tasks, listId: listId, review: .init()).tasks
    }

    public func sync(tasks: [TaskItem], listId: String?, review: SyncDeletionReview) async throws
        -> (tasks: [TaskItem], review: SyncDeletionReview)
    {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !syncing else { continuation.resume(throwing: IntegrationError.syncInProgress); return }
                let list = listId.map { store.calendar(withIdentifier: $0) } ?? store.defaultCalendarForNewReminders()
                guard remindersAccess() == .granted, let list, list.allowedEntityTypes.contains(.reminder) else {
                    Log.sync.warning("Reminders list unavailable. Deletions suppressed.")
                    let any = remindersAccess() == .granted && !store.calendars(for: .reminder).isEmpty
                    continuation.resume(throwing: remindersAccess() != .granted ? ReminderFetchError.unreadable
                        : !any ? .noLists : listId == nil ? .noDefault : .gone)
                    return
                }
                syncing = true
                store.fetchReminders(matching: store.predicateForReminders(in: [list])) { reminders in
                    self.queue.async {
                        defer { self.syncing = false }
                        do {
                            guard let reminders, self.remindersAccess() == .granted,
                                  self.store.calendar(withIdentifier: list.calendarIdentifier) != nil else {
                                throw ReminderFetchError.unreadable
                            }
                            continuation.resume(returning: try self.merge(tasks, reminders, list, review: review))
                        } catch {
                            Log.sync.error("Reminders sync failed: \(error.localizedDescription, privacy: .public)")
                            self.store.reset()
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    enum ReminderFetchError: LocalizedError {
        case unreadable, gone, noDefault, noLists
        var errorDescription: String? {
            switch self {
            case .unreadable: "Couldn’t read the selected Reminders list."
            case .gone: "Your chosen Reminders list is gone. Choose another in Settings › Reminders."
            case .noDefault: "Reminders has no default list. Choose a list in Settings › Reminders."
            case .noLists: "Reminders has no lists yet. Add one in the Reminders app, then sync again."
            }
        }
    }

    private func snapshot(_ reminder: EKReminder) -> TaskItem {
        let created = reminder.creationDate ?? Date()
        var task = TaskItem(title: reminder.title ?? "", notes: reminder.notes ?? "",
                            dueDate: dueDate(reminder),
                            completedAt: reminder.isCompleted ? reminder.completionDate ?? reminder.lastModifiedDate ?? created : nil,
                            reminderId: reminder.calendarItemIdentifier, now: created)
        task.updatedAt = reminder.lastModifiedDate ?? created
        return task
    }

    private func merge(_ tasks: [TaskItem], _ reminders: [EKReminder], _ list: EKCalendar, review: SyncDeletionReview) throws
        -> (tasks: [TaskItem], review: SyncDeletionReview)
    {
        let byID = Dictionary(reminders.map { ($0.calendarItemIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        let remote = reminders.map { reminder in
            let url = reminder.url
            let owner = ProductMigration.recognizes(url?.scheme) && url?.host == "task"
                ? url.flatMap { UUID(uuidString: $0.lastPathComponent) } : nil
            return ReminderMerge.Remote(task: snapshot(reminder), owner: owner)
        }
        let listID = list.calendarIdentifier
        let local = deletionHistory.unlinkDeleted(tasks, list: listID)
        let parts = PartReminderSync(tasks: local, remote: remote)
        if parts.suspendsSync(remote: remote) { return (tasks, review) }
        var plan = try ReminderMerge.plan(local: parts.outbound, now: now, review: review,
                                          writable: list.allowsContentModifications,
                                          existsOutsideList: { store.calendarItem(withIdentifier: $0) != nil }) { remote }
        parts.reconcile(&plan, remote: remote, now: now, writable: list.allowsContentModifications)
        var saved: [(Int, EKReminder)] = []
        for id in plan.deletes {
            if let reminder = byID[id] { try store.remove(reminder, commit: false) }
        }
        for i in plan.writes {
            let task = plan.tasks[i]
            let reminder: EKReminder
            if let id = task.reminderId, let existing = byID[id] {
                reminder = existing
            } else {
                reminder = EKReminder(eventStore: store)
                reminder.calendar = list
                reminder.url = URL(string: "dobear://task/\(task.id.uuidString)")
            }
            if reminder.title != task.title { reminder.title = task.title }
            if (reminder.notes ?? "") != task.notes { reminder.notes = task.notes }
            if task.dueDate != dueDate(reminder) {
                Self.setDue(task.dueDate, on: reminder)
            }
            if reminder.isCompleted != task.isDone { reminder.isCompleted = task.isDone }
            if reminder.completionDate != task.completedAt { reminder.completionDate = task.completedAt }
            try store.save(reminder, commit: false)
            saved.append((i, reminder))
        }
        if !saved.isEmpty || !plan.deletes.isEmpty { try store.commit() }
        for (i, reminder) in saved {
            let written = snapshot(reminder)
            plan.tasks[i].reminderId = written.reminderId
            plan.tasks[i].reminderSyncBase = ReminderSyncBase(local: plan.tasks[i], remote: written)
        }
        deletionHistory.committed(plan.deletes, outbound: parts.outbound, remote: remote, list: listID)
        let merged = parts.collapse(plan.tasks, now: now)
        return (deletionHistory.unlinkDeleted(merged, list: listID), plan.review)
    }

    /// A repeating reminder must have a date, or macOS refuses it and with it the whole sync. Taking the date away ends
    /// the repeat, as it does in Reminders.
    static func setDue(_ date: Date?, on reminder: EKReminder) {
        if date == nil { reminder.recurrenceRules = nil }
        reminder.dueDateComponents = date.map { dueComponents($0) }
    }

    /// Due on a day, not at midnight: Reminders shows a time, and is late, only when the task has one.
    public static func dueComponents(_ date: Date, calendar: Calendar = AppCalendar.current) -> DateComponents {
        let day: Set<Calendar.Component> = [.year, .month, .day]
        return calendar.dateComponents(date == calendar.startOfDay(for: date) ? day : day.union([.hour, .minute, .second]), from: date)
    }

    private func dueDate(_ reminder: EKReminder) -> Date? {
        guard let components = reminder.dueDateComponents else { return nil }
        var calendar = components.calendar ?? Calendar(identifier: .gregorian)
        calendar.timeZone = components.timeZone ?? .autoupdatingCurrent
        return calendar.date(from: components)
    }

}
