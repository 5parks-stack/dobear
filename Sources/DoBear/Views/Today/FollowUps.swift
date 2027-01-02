import Combine
import DoBearCore
import DoBearPlanner
import SwiftUI

/// "Any follow-ups?" on Today: holds the event being asked about and what is typed, so changing screens loses nothing.
/// Which event to ask about is decided by `FollowUpRule`.
@MainActor final class FollowUps: ObservableObject {
  @Published private(set) var event: ExternalEvent?
  @Published private(set) var added: [UUID] = []
  @Published var draft = ""
  private weak var env: AppEnvironment?
  private var observers = Set<AnyCancellable>()

  func attach(_ env: AppEnvironment) {
    guard self.env == nil else { return }
    self.env = env
    let changes: [AnyPublisher<Void, Never>] = [
      env.$events.map { _ in }.eraseToAnyPublisher(),
      env.store.$data.map { [$0.settings.followUpCalendars ?? [], $0.settings.hiddenCalendarIds, Set(($0.followUpsClosed ?? [:]).keys)] }
        .removeDuplicates().map { _ in }.eraseToAnyPublisher(),
      env.engine.$session.map { $0 != nil }.removeDuplicates().map { _ in }.eraseToAnyPublisher(),
      Timer.publish(every: 30, on: .main, in: .common).autoconnect().map { _ in }.eraseToAnyPublisher(),
      NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).map { _ in }.eraseToAnyPublisher(),
    ]
    Publishers.MergeMany(changes).receive(on: RunLoop.main)
      .sink { [weak self, weak env] in if let env { self?.refresh(env) } }.store(in: &observers)
  }

  func refresh(_ env: AppEnvironment) {
    let now = AppClock.now, data = env.store.data
    let focusing = env.engine.session != nil
    // Someone is part-way through this event: a later one waits until they press Done.
    if let held = answering, data.settings.asksFollowUps(held.calendarId),
       !draft.isEmpty || FollowUpRule.asks(about: held, data: data, now: now) {
      return show(focusing ? nil : env.events.first { $0.id == held.id } ?? held)
    }
    if answering != nil { reset() }
    show(FollowUpRule.next(events: env.events, data: data, now: now, focusing: focusing))
  }

  /// Return: the line becomes a task linked to the event, and the field is ready for another.
  func add(_ env: AppEnvironment) {
    guard let event else { return }
    var id: UUID?
    withAnimation(DS.animation(Theme.Motion.list)) {
      env.store.mutate { id = FollowUpRule.add(draft, to: event, in: &$0, now: AppClock.now) }
      if let id { added.append(id) }
      draft = ""
    }
    answering = event
  }

  /// Done: adds a line still in the field, then closes the question for good.
  func done(_ env: AppEnvironment) {
    guard let event else { return }
    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add(env) }
    env.store.mutate(undoable: false) { FollowUpRule.close(event, events: env.events, in: &$0, now: AppClock.now) }
    reset()
    refresh(env)
  }

  /// Typing keeps the question on this event.
  func typed() { if !draft.isEmpty, let event { answering = event } }

  /// The event being answered, kept while a focus session hides the card.
  private var answering: ExternalEvent?
  private func reset() { answering = nil; added = []; draft = "" }
  private func show(_ next: ExternalEvent?) {
    guard next != event else { return }
    withAnimation(DS.animation(Theme.Motion.list)) { event = next }
  }
}

/// One row under Today's top cards (two in a narrow window). Nothing is drawn when there is nothing to ask.
struct FollowUpCard: View {
  @ObservedObject var followUps: FollowUps
  var narrow = false
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @FocusState private var typing: Bool
  var body: some View {
    if let event = followUps.event {
      let hidden = event.isPrivate || store.settings.ai.privateCalendarIds.contains(event.calendarId)
      VStack(spacing: 8) {
        HStack(spacing: 10) {
          Image(systemName: "checklist").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 18)
          Text("Any follow-ups?").font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).fixedSize()
          Text(hidden ? "Busy" : event.title).font(Theme.Font.ui).foregroundStyle(Theme.muted).lineLimit(1)
            .help(CalendarTileTime.range(event.start, event.end))
          if narrow { Spacer(minLength: 0) } else { field }
          Button("Done") { followUps.done(env) }.buttonStyle(.ds(.secondary, size: .small))
        }
        if narrow { field.padding(.trailing, 6) }
      }
      .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 8)
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .transition(.opacity)
    }
  }

  private var field: some View {
    let count = followUps.added.filter { store.task($0) != nil }.count
    return HStack(spacing: 6) {
      Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
      TextField("Add a task", text: $followUps.draft).textFieldStyle(.plain).font(Theme.Font.ui).focused($typing)
        .onSubmit { followUps.add(env); typing = true }
        .onChange(of: followUps.draft) { followUps.typed() }
        .onExitCommand { if followUps.draft.isEmpty { followUps.done(env) } else { followUps.draft = "" } }
      if count > 0 {
        Text("\(count) added").font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted).fixedSize()
      }
    }
    .padding(.horizontal, 9).frame(minWidth: 150, maxWidth: .infinity).frame(height: 28)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.line2))
  }
}
