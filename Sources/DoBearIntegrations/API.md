# Calendar and reminders

Keep one instance of each service in the app environment. Only the explicit request methods ask for macOS permission. Reads return empty arrays on denial. Reminder sync on denial returns the input tasks.

```swift
let calendars = EventKitCalendarService(savedCalendarId: store.settings.doBearCalendarId)
let reminders = EventKitRemindersService()

// Calendar connection button
if await calendars.requestCalendarAccess() {
    let id = try calendars.ensureDoBearCalendar(existingId: store.settings.doBearCalendarId)
    store.updateSettings { $0.doBearCalendarId = id }
    let eventID = try calendars.upsertMirror(of: block, calendarId: id)
    // Persist eventID in block.calendarEventId.
}
calendars.onChange { Task { @MainActor in environment.refreshEvents() } }
let external = calendars.events(in: week, calendarIds: /* all known ids minus store.settings.hiddenCalendarIds, or nil */ visible,
                                privateCalendarIds: store.settings.ai.privateCalendarIds)
```

Call `deleteMirror(eventId:)` with a previously saved event ID when a block is removed. Both calendar writes can throw. Treat calendar titles and private event metadata as local data.

```swift
if await reminders.requestRemindersAccess() {
    let snapshot = store.data.tasks   // includes synced tombstones
    let merged = try await reminders.sync(tasks: snapshot, listId: store.settings.remindersListId)
    store.mutate(undoable: false) { data in
        for task in merged {
            if let i = data.tasks.firstIndex(where: { $0.id == task.id }) {
                if data.tasks[i] == snapshot.first(where: { $0.id == task.id }) { data.tasks[i] = task }
            } else { data.tasks.append(task) }
        }
    }
}
```

Serialise sync requests and persist returned reminder IDs. Use the complete task array, including tombstones. Passing only live tasks can reimport a deleted task. Set effective task privacy before sync if the caller also applies goal or tag privacy. The service leaves items in other lists alone. A newer local deletion removes a linked reminder, and a newer reminder edit wins over an older local deletion.
