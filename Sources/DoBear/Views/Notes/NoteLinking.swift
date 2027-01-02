import DoBearCore
import DoBearPlanner
import SwiftUI

// Keep the saved references for Undo, but only offer links to work that can still open.
extension DataStore {
  func linkedTask(_ id: UUID?) -> TaskItem? {
    guard let item = task(id), !item.isDeleted else { return nil }
    return item
  }

  func linkedGoal(_ id: UUID?) -> Goal? {
    guard let item = goal(id), !item.isDeleted else { return nil }
    return item
  }
}

/// Revision-scoped index of linked notes, so row badges stay O(1).
@MainActor enum NoteIndex {
  private static weak var indexedStore: DataStore?
  private static var revision = -1
  private static var byTask: [UUID: [Note]] = [:], byBlock: [UUID: [Note]] = [:], byEvent: [String: [Note]] = [:]

  static func notes(for ref: NoteItemRef, store: DataStore) -> [Note] {
    rebuild(store)
    switch ref {
    case .goal, .milestone, .habit: return store.notes.filter { $0.links.contains(ref) }
    case .task(let id): return byTask[id] ?? []
    case .block(let id):
      let own = byBlock[id] ?? []
      guard let taskId = store.block(id)?.taskId else { return own }
      return own + (byTask[taskId] ?? []).filter { n in !own.contains { $0.id == n.id } }
    case .event(let id): return byEvent[id] ?? []
    }
  }

  private static func rebuild(_ store: DataStore) {
    guard indexedStore !== store || revision != store.revision else { return }
    indexedStore = store
    revision = store.revision
    byTask = [:]; byBlock = [:]; byEvent = [:]
    for n in store.notes {
      for ref in n.links {
        if case .task(let t) = ref { byTask[t, default: []].append(n) }
        if case .block(let b) = ref { byBlock[b, default: []].append(n) }
        if case .event(let e) = ref { byEvent[e, default: []].append(n) }
      }
    }
  }
}

/// Small note icon for any row or tile with linked notes. Click opens the note in a popover.
struct NoteBadge: View {
  let itemRef: NoteItemRef
  var size: CGFloat = 9
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @State private var open = false
  init(itemRef: NoteItemRef, size: CGFloat = 9) { self.itemRef = itemRef; self.size = size }
  var body: some View {
    let notes = NoteIndex.notes(for: itemRef, store: store)
    if !notes.isEmpty {
      Button { open.toggle() } label: {
        Image(systemName: "note.text").font(.system(size: size)).foregroundStyle(Theme.faint)
          .frame(width: size + 7, height: size + 7).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(notes.count == 1 ? "Note" : "\(notes.count) notes")
      .popover(isPresented: $open, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(notes.prefix(3)) { n in
            VStack(alignment: .leading, spacing: 6) {
              MarkdownText(text: n.text, lineLimit: 8)
              HStack {
                Text(TimeFormat.date(n.updatedAt)).font(Theme.Font.caption).foregroundStyle(Theme.faint)
                Spacer()
                Button("Open") { open = false; DispatchQueue.main.async { ws.noteEditor = n } }
                  .buttonStyle(.ds(.ghost, size: .small))
              }
            }
            if n.id != notes.prefix(3).last?.id { Hairline() }
          }
        }
        .padding(14).frame(width: 300).doBearAppearance()
      }
    }
  }
}

/// One link of a note, for chips.
struct NoteLink: Identifiable, Hashable {
  let ref: NoteItemRef
  let title: String
  let when: Date?
  let symbol: String
  var id: NoteItemRef { ref }
  var label: String {
    guard let when else { return title }
    return title + " · " + TimeFormat.dayTime(when)
  }
}

@MainActor extension NoteLinks {
  static func links(_ n: Note, store: DataStore, env: AppEnvironment) -> [NoteLink] {
    var out: [NoteLink] = []
    for ref in n.links {
      if case .goal(let id) = ref, let g = store.linkedGoal(id) {
        out.append(NoteLink(ref: ref, title: g.title, when: nil, symbol: "target"))
      }
      if case .milestone(let id) = ref, let m = store.milestones.first(where: { $0.id == id }), store.linkedGoal(m.goalId) != nil {
        out.append(NoteLink(ref: ref, title: m.title, when: nil, symbol: "flag"))
      }
      if case .habit(let id) = ref, let h = store.habits.first(where: { $0.id == id }) {
        out.append(NoteLink(ref: ref, title: h.title, when: nil, symbol: "square.grid.3x3"))
      }
      if case .task(let id) = ref, let t = store.linkedTask(id) {
        let block = store.blocks.first { $0.taskId == id && $0.completedAt == nil }
        out.append(NoteLink(ref: .task(id), title: t.title, when: block?.start ?? t.dueDate, symbol: "checklist"))
      }
      if case .block(let id) = ref, let b = store.block(id) {
        out.append(NoteLink(ref: .block(id), title: b.title, when: b.start, symbol: "calendar"))
      }
      if case .event(let id) = ref {
        let e = env.events.first { $0.id == id }
        let hidden = e.map { $0.isPrivate || store.settings.ai.privateCalendarIds.contains($0.calendarId) } ?? false
        out.append(NoteLink(ref: .event(id), title: hidden ? "Busy" : e?.title ?? n.subjectTitle ?? "Event", when: e?.start, symbol: "calendar"))
      }
    }
    return out
  }

  /// Opens an item's detail sheet via the Workspace.
  static func open(_ ref: NoteItemRef, env: AppEnvironment) {
    let ws = Workspace.shared
    ws.noteEditor = nil
    DispatchQueue.main.async {
      switch ref {
      case .task(let id): ws.openTask(id, env: env)
      case .goal(let id): ws.detail = .goal(id)
      case .milestone(let id): ws.detail = .milestone(id)
      case .habit(let id): env.openHabit(id)
      case .block(let id):
        if let b = env.store.block(id) { env.go(.week); env.selectedDate = b.start }
        ws.detail = .block(id)
      case .event(let id): ws.detail = .event(id)
      }
    }
  }
}

/// "Design review · Wed 12:00" chip, with the sidebar’s symbol for that kind of item.
struct NoteLinkChip: View {
  @EnvironmentObject var env: AppEnvironment
  let link: NoteLink
  var remove: (() -> Void)? = nil
  var beforeOpen: (() -> Void)? = nil
  var body: some View {
    HStack(spacing: 4) {
      Button { beforeOpen?(); NoteLinks.open(link.ref, env: env) } label: {
        HStack(spacing: 5) {
          Image(systemName: link.symbol).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.faint)
          // Only the title shortens; the time always shows in full.
          HStack(spacing: 0) {
            Text(link.title).lineLimit(1).frame(maxWidth: 194, alignment: .leading)
            if let when = link.when { Text(" · " + TimeFormat.dayTime(when)).fixedSize() }
          }
          .font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink2)
        }
      }
      .buttonStyle(.plain)
      .help("Open \(link.title)")
      if let remove {
        Button(action: remove) {
          Image(systemName: "xmark").font(Theme.Font.inlineClose).foregroundStyle(Theme.faint).frame(width: 14, height: 14)
        }
        .buttonStyle(.plain).accessibilityLabel("Unlink").help("Remove link")
      }
    }
    .padding(.leading, 9).padding(.trailing, remove == nil ? 9 : 5).frame(height: 24)
    .background(Theme.surface3, in: Capsule())
  }
}

/// The "+" at the end of a note's links.
struct AddLinkChip: View {
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
        .frame(width: 24, height: 24)
        .overlay(Circle().strokeBorder(Theme.line2))
        .contentShape(Circle())
    }
    .buttonStyle(.plain).accessibilityLabel("Add link").help("Add link")
  }
}

/// A search picker over tasks (and optionally calendar events).
struct ItemPicker: View {
  let title: String
  var includeEvents = false
  var exclude: Set<UUID> = []
  /// Disables tasks the rule rejects (e.g. a dependency cycle).
  var allowed: (TaskItem) -> Bool = { _ in true }
  let pick: (NoteItemRef) -> Void
  let close: () -> Void
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var text = ""
  var body: some View {
    let q = text.trimmingCharacters(in: .whitespaces).lowercased()
    let tasks = store.tasks.filter { $0.habitId == nil && (includeEvents || !$0.isDone) && !exclude.contains($0.id) && (q.isEmpty || $0.title.lowercased().contains(q)) }
    let other = includeEvents ? extraItems(q) : []
    let events = includeEvents ? env.events.filter { !$0.isPrivate && (q.isEmpty || $0.title.lowercased().contains(q)) } : []
    SheetChrome(title: title, width: 420, close: close) {
      VStack(alignment: .leading, spacing: 8) {
        SearchField(text: $text, prompt: includeEvents ? "Search items" : "Search tasks", width: nil)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(tasks) { t in
              let ok = allowed(t)
              row(symbol: "checklist", title: t.title, detail: store.goal(t.goalId)?.title, enabled: ok) { pick(.task(t.id)) }
            }
            ForEach(other) { item in
              row(symbol: item.symbol, title: item.label, detail: nil, enabled: true) { pick(item.ref) }
            }
            if !events.isEmpty {
              SectionHeader(title: "Events").padding(.top, 10).padding(.bottom, 4).padding(.horizontal, 8)
              ForEach(events) { e in
                row(symbol: "calendar", title: e.title, detail: TimeFormat.dayTime(e.start), enabled: true) {
                  pick(.event(e.id))
                }
              }
            }
            if tasks.isEmpty && events.isEmpty && other.isEmpty { EmptyState(symbol: "magnifyingglass", title: "Nothing found").padding(.vertical, 20) }
          }
        }
        .frame(height: 280)
      }
    } footer: {
      Button("Cancel", action: close).buttonStyle(.ds(.secondary))
    }
    .onExitCommand(perform: close)
  }
  private func extraItems(_ q: String) -> [NoteLink] {
    var rows: [NoteLink] = []
    for g in store.goals { rows.append(.init(ref: .goal(g.id), title: g.title, when: nil, symbol: "target")) }
    for m in store.milestones { rows.append(.init(ref: .milestone(m.id), title: m.title, when: nil, symbol: "flag")) }
    for h in store.habits { rows.append(.init(ref: .habit(h.id), title: h.title, when: nil, symbol: "square.grid.3x3")) }
    for b in store.blocks { rows.append(.init(ref: .block(b.id), title: b.title, when: b.start, symbol: "calendar")) }
    return rows.filter { q.isEmpty || $0.title.lowercased().contains(q) }
  }

  private func row(symbol: String, title: String, detail: String?, enabled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(Theme.faint).frame(width: 14)
        Text(title).font(Theme.Font.ui).foregroundStyle(enabled ? Theme.ink : Theme.faint).lineLimit(1)
        Spacer(minLength: 6)
        if let detail { Text(detail).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1) }
      }
      .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle())
    .disabled(!enabled)
  }
}
