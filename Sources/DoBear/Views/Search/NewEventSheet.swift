import DoBearCore
import SwiftUI

/// What a new event starts with: the day (Calendar's selected day, or today).
struct NewEventSeed: Identifiable, Hashable {
  let id = UUID()
  var day: Date = AppClock.now
  /// Drag-to-create on the calendar: the exact range.
  var start: Date? = nil
  var end: Date? = nil
  /// Edit mode: the event (in a writable calendar) to rewrite or delete.
  var editing: ExternalEvent? = nil
  static func edit(_ event: ExternalEvent) -> NewEventSeed {
    NewEventSeed(day: event.start, start: event.start, end: event.end, editing: event)
  }
}

/// "New event": a compact sheet that writes a real calendar event. Return saves, Esc or ✕ closes.
struct NewEventSheet: View {
  let seed: NewEventSeed
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @State private var title = ""
  @State private var day = AppClock.now
  @State private var start = AppClock.now
  @State private var end = AppClock.now
  @State private var allDay = false
  @State private var calendarId = ""
  @State private var location = ""
  @State private var notes = ""
  @State private var error: String?
  @State private var granting = false
  @State private var confirmDelete = false
  /// Days an all-day event spans (edit mode keeps multi-day events whole).
  @State private var allDaySpan = 1

  private var access: AccessState { env.calendarService?.calendarAccess() ?? .denied }
  private var writable: [CalendarInfo] { env.calendars.filter(\.isWritable) }

  /// Moving the start by hand keeps the duration. Times the sheet fills in itself never go through here.
  private var movingStart: Binding<Date> {
    Binding(get: { start }, set: {
      end = $0.addingTimeInterval(max(15 * 60, end.timeIntervalSince(start)))
      start = $0
    })
  }

  var body: some View {
    let granted = access == .granted
    SheetChrome(title: seed.editing == nil ? "New event" : "Edit event", width: 440, close: close) {
      VStack(alignment: .leading, spacing: 10) {
        if !granted {
          HStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark").font(.system(size: 13)).foregroundStyle(Theme.muted)
            Text("Calendar access needed").font(Theme.Font.ui).foregroundStyle(Theme.ink2).fixedSize()
            Spacer(minLength: 8)
            Button(granting ? "Waiting…" : "Grant access") { grant() }
              .buttonStyle(.ds(.secondary, size: .small)).fixedSize().disabled(granting)
          }
          .padding(.vertical, 6)
          .overlay(alignment: .bottom) { Hairline() }
        }
        TextField("Title", text: $title).textFieldStyle(.plain).font(Theme.Font.bodyLargeStrong)
          .padding(.horizontal, 10).padding(.vertical, 8)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        row("Date") {
          JournalDateButton(date: $day, showsTime: false)
          Spacer(minLength: 8)
          Text("All-day").font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted).fixedSize()
          DSSwitch(isOn: $allDay)
        }
        if !allDay {
          row("Time") {
            DatePicker("", selection: movingStart, displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
            Text("–").foregroundStyle(Theme.faint)
            DatePicker("", selection: $end, displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
            Spacer(minLength: 0)
          }
        }
        row("Calendar") {
          Menu {
            ForEach(writable) { c in
              Button { calendarId = c.id } label: { Text(c.title + (c.sourceTitle.isEmpty ? "" : " · " + c.sourceTitle)) }
            }
          } label: {
            HStack(spacing: 6) {
              Circle().fill(Self.color(writable.first { $0.id == calendarId })).frame(width: 8, height: 8)
              Text(writable.first { $0.id == calendarId }?.title ?? Defaults.calendarName).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
            }
          }
          .menuStyle(.button).buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          .disabled(writable.isEmpty)
          Spacer(minLength: 0)
        }
        row("Location") {
          TextField("Add location", text: $location).textFieldStyle(.plain).font(Theme.Font.ui)
            .padding(.horizontal, 8).frame(height: 26)
            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        TextField("Notes", text: $notes, axis: .vertical).textFieldStyle(.plain).font(Theme.Font.ui).lineLimit(2...5)
          .padding(.horizontal, 10).padding(.vertical, 8)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        if let error {
          Text(error).font(Theme.Font.body).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true)
        }
      }
    } footer: {
      if seed.editing != nil {
        Button("Delete") { confirmDelete = true }.buttonStyle(.ds(.secondary)).disabled(!granted)
          .confirmationDialog("Delete this event?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive, action: delete)
          }
      }
      Spacer()
      Button("Cancel", action: close).buttonStyle(.ds(.secondary))
      Button(seed.editing == nil ? "Add event" : "Save", action: save).buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
        .disabled(!granted || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .onAppear(perform: setUp)
    .onChange(of: env.calendars) { if calendarId.isEmpty && seed.editing == nil { pickDefaultCalendar() } }
    .onExitCommand(perform: close)
    .undoableDraft($day, "Day").undoableDraft($start, "Start").undoableDraft($end, "End")
    .undoableDraft($allDay, "All day").undoableDraft($calendarId, "Calendar").undoableDraft($allDaySpan, "Days")
  }

  static func color(_ info: CalendarInfo?) -> Color {
    guard let hex = info?.colorHex, let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else {
      return Theme.meetingEdge
    }
    return Color(hex: v)
  }

  private func row<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
    HStack(spacing: 8) {
      Text(label).font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted).frame(width: 64, alignment: .leading)
      c()
    }
    .frame(minHeight: 28)
  }

  private func setUp() {
    let cal = env.calendar
    day = cal.startOfDay(for: seed.day)
    // Next whole hour (today) or 9:00 (another day); one hour long.
    let now = AppClock.now
    let base: Date
    if cal.isDate(seed.day, inSameDayAs: now) {
      base = cal.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now
    } else {
      base = cal.date(bySettingHour: 9, minute: 0, second: 0, of: seed.day) ?? seed.day
    }
    if let event = seed.editing {
      let d = EventCreation.draft(from: event, calendar: cal)
      title = d.title; allDay = d.isAllDay; start = d.start; end = d.end
      calendarId = d.calendarId; location = d.location ?? ""; notes = d.notes ?? ""
      allDaySpan = max(1, (cal.dateComponents([.day], from: cal.startOfDay(for: d.start), to: cal.startOfDay(for: d.end)).day ?? 0) + 1)
      // Times to start from when it stops being all day.
      if d.isAllDay {
        start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? d.start
        end = start.addingTimeInterval(3600)
      }
      return
    }
    start = seed.start ?? base
    // After 23:00 the next whole hour is tomorrow's.
    day = cal.startOfDay(for: start)
    end = seed.end ?? base.addingTimeInterval(3600)
    pickDefaultCalendar()
  }

  private func pickDefaultCalendar() {
    calendarId = EventCreation.defaultCalendarId(env.calendars, doBearId: store.settings.doBearCalendarId) ?? ""
  }

  private func grant() {
    granting = true
    Task {
      await env.connectCalendar()
      granting = false
      pickDefaultCalendar()
    }
  }

  /// Combines the chosen day with a time of day.
  private func on(_ time: Date) -> Date {
    let cal = env.calendar
    let c = cal.dateComponents([.hour, .minute], from: time)
    return cal.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: day) ?? day
  }

  private func save() {
    guard let service = env.calendarService else { error = EventDraftError.unsupported.localizedDescription; return }
    var s = on(start), e = on(end)
    if !allDay && e <= s { e = env.calendar.date(byAdding: .day, value: 1, to: e) ?? e }  // ends after midnight
    // An event that ran for more than a day still ends as many days later; only its times are shown here.
    if !allDay, let old = seed.editing, !old.isAllDay, old.end.timeIntervalSince(old.start) >= 86_400 {
      let cal = env.calendar, days = cal.dateComponents([.day], from: cal.startOfDay(for: old.start), to: cal.startOfDay(for: old.end)).day ?? 0
      e = cal.date(byAdding: .day, value: days, to: on(end)) ?? e
    }
    if allDay { s = day; e = env.calendar.date(byAdding: .day, value: seed.editing?.isAllDay == true ? allDaySpan - 1 : 0, to: day) ?? day }
    let draft = EventDraft(title: title, start: s, end: e, isAllDay: allDay, calendarId: calendarId, location: location, notes: notes)
    do {
      if let original = seed.editing {
        let event = try EventCreation.update(original, with: draft, service: service, calendars: env.calendars, calendar: env.calendar)
        env.events.removeAll { $0.id == original.id || $0.id == event.id }
        env.events.append(event)
        env.refreshEvents()
        close()
        return
      }
      let event = try EventCreation.create(draft, service: service, calendars: env.calendars, calendar: env.calendar)
      // Show it at once; EventKit's change notification refreshes the real list moments later.
      if !env.events.contains(where: { $0.id == event.id }) { env.events.append(event) }
      env.refreshEvents()
      close()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func delete() {
    guard let service = env.calendarService, let event = seed.editing else { return }
    do {
      try EventCreation.delete(event, service: service)
      env.events.removeAll { $0.id == event.id }
      env.refreshEvents()
      close()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func close() { ws.newEvent = nil }
}

/// "New ⌘N": Task / Event / Note / List. Used by the Tasks header and the Calendar toolbar.
/// A button with a small popover menu, so the label keeps its own look.
struct NewItemMenu<Label: View>: View {
  var listId: UUID? = nil
  var day: Date? = nil
  var includeNote = true
  var includeList = true
  var includeCapture = false
  @ViewBuilder var label: () -> Label
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  @State private var open = false
  var body: some View {
    Button { open.toggle() } label: { label() }
      .popover(isPresented: $open, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 1) {
          item("Task", "checklist", "⌘N") { ws.newTask = NewTaskSeed(listId: listId) }
          item("Event", "calendar", "⌥⌘N") { ws.newEvent = NewEventSeed(day: day ?? AppClock.now) }
          if day != nil {
            item("Protected time", "lock.shield", nil) { ws.newProtected = .on(day ?? AppClock.now, calendar: env.calendar) }
          }
          if includeNote {
            item("Note", "note.text", nil) {
              let note = Note(text: "")
              ws.selectedNote = note.id
              env.store.upsert(note, in: \.noteList)
              withAnimation(DS.animation(Theme.Motion.spring)) { env.screen = .notes }
            }
          }
          if includeList { item("List", "list.bullet", nil) { ws.newListPrompt = true } }
          if includeCapture {
            Hairline().padding(.vertical, 4).padding(.horizontal, 6)
            item("Quick capture", "plus", "⇧⌘A") { env.panels.capture() }
          }
        }
        .padding(6).frame(width: 200).doBearAppearance()
      }
  }
  private func item(_ title: String, _ symbol: String, _ shortcut: String?, action: @escaping () -> Void) -> some View {
    Button {
      open = false
      DispatchQueue.main.async(execute: action)
    } label: {
      HStack(spacing: 9) {
        Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 16)
        Text(title).font(Theme.Font.ui).foregroundStyle(Theme.ink)
        Spacer(minLength: 8)
        if let shortcut { Text(shortcut).font(Theme.Font.caption).foregroundStyle(Theme.faint) }
      }
      .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle())
  }
}
