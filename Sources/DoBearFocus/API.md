# Focus services

Own a single `FocusEngine` on the main actor. The engine owns the blocker, tracker, audio and bridge. The bridge listens only after the app explicitly starts it.

```swift
let engine = FocusEngine()
engine.bridge.onFailure = { error in environment.notice = error.localizedDescription }
try engine.bridge.start()
engine.blocker.shieldRequest = { name, bundleID, seconds, canUnlock in
    // Raise the shield panel. Its unlock action calls engine.blocker.unlock(bundleID).
}
engine.persist = { value, spans in
    store.mutate(undoable: false) { data in
        if let i = data.sessions.firstIndex(where: { $0.id == value.id }) {
            data.sessions[i] = value
        } else { data.sessions.append(value) }
        data.activity[value.id] = spans
    }
}
engine.start(FocusSession(title: "Draft", plannedMinutes: 25, blocking: .soft,
                          blockedApps: preset.apps, blockedDomains: preset.domains),
             preferences: store.settings.focus)
```

Observe `session`, `remaining` (seconds) and `isPaused`. Call `pause()`, `resume()`, `complete()` or `cancel()`. Pausing freezes the countdown and activity collection while retaining the blocking policy. Completing early and cancelling are unavailable in locked sessions. Finishing sets the session end date, cancellation also sets a tombstone. The persistence closure receives transitions, including final spans and the session ID.

Use `engine.sounds.volume` (0–1) for output gain. The engine handles the selected sound and end chime. The extension bridge uses ISO-8601 dates and exposes GET /v1/policy, POST /v1/activity, POST /v1/blocked and POST /v1/unlock on 127.0.0.1:47823. An absent end date means the timer is paused or inactive. Successful soft unlocks last five minutes. The tracker records app/domain spans for the current session only and removes identifiers from private and idle spans.

```swift
let apps = AppCatalog.installed() // id, name, NSImage icon
let keys = GlobalHotKeys(quickCapture: openCapture, toggleWidget: toggleWidget, showMain: showMain)
let registered = LoginItem.setEnabled(true)
```

Retain the hotkey wrapper to keep registrations active. Read `failedKeys` to detect shortcut conflicts and `LoginItem.status` to reflect macOS approval state.
