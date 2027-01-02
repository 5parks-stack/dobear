import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Markdown

/// Renders the Markdown subset notes use: # headings, **bold**, *italic*, [links](…), - [ ] checklists and - bullets.
/// Checklist boxes are live when `toggle` is given.
struct MarkdownText: View {
  let text: String
  var lineLimit: Int? = nil
  var toggle: ((Int) -> Void)? = nil
  var body: some View {
    let lines = text.components(separatedBy: "\n")
    let count = min(lines.count, lineLimit ?? lines.count)
    LazyVStack(alignment: .leading, spacing: 4) {
      ForEach(0..<count, id: \.self) { index in
        line(lines[index], index: index)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func line(_ raw: String, index: Int) -> some View {
    let t = raw.trimmingCharacters(in: .whitespaces)
    if t.isEmpty {
      Color.clear.frame(height: 4)
    } else if let level = Self.heading(t) {
      Self.inline(String(t.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces))
        .font(.system(size: level == 1 ? 17 : level == 2 ? 15 : 13.5, weight: .semibold))
        .foregroundStyle(Theme.ink).padding(.top, index == 0 ? 0 : 4)
    } else if let checked = Self.checkbox(t) {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        Button { toggle?(index) } label: {
          Image(systemName: checked ? "checkmark.square.fill" : "square")
            .font(.system(size: 12)).foregroundStyle(checked ? Theme.ok : Theme.muted)
        }
        .buttonStyle(.plain).disabled(toggle == nil)
        Self.inline(String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces))
          .font(Theme.Font.ui).foregroundStyle(checked ? Theme.muted : Theme.ink2).strikethrough(checked)
      }
    } else if t.hasPrefix("- ") || t.hasPrefix("* ") {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        Text("•").foregroundStyle(Theme.faint)
        Self.inline(String(t.dropFirst(2))).font(Theme.Font.ui).foregroundStyle(Theme.ink2)
      }
    } else {
      Self.inline(t).font(Theme.Font.ui).foregroundStyle(Theme.ink2).lineSpacing(2.5)
    }
  }

  static func heading(_ t: String) -> Int? {
    let n = t.prefix { $0 == "#" }.count
    return n > 0 && n <= 3 && t.dropFirst(n).hasPrefix(" ") ? n : nil
  }
  static func checkbox(_ t: String) -> Bool? {
    let l = t.lowercased()
    if l.hasPrefix("- [ ]") { return false }
    if l.hasPrefix("- [x]") { return true }
    return nil
  }
  static func inline(_ s: String) -> Text {
    if let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
      return Text(a)
    }
    return Text(s)
  }
  /// Flips the checklist box on one line.
  static func toggled(_ text: String, line: Int) -> String {
    var lines = text.components(separatedBy: "\n")
    guard lines.indices.contains(line) else { return text }
    let l = lines[line]
    if let r = l.range(of: "- [ ]") { lines[line] = l.replacingCharacters(in: r, with: "- [x]") }
    else if let r = l.range(of: "- [x]", options: .caseInsensitive) { lines[line] = l.replacingCharacters(in: r, with: "- [ ]") }
    return lines.joined(separator: "\n")
  }
}

// MARK: - Note editor

struct NoteEditorSheet: View {
  @State var note: Note
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  @State private var linking = false
  /// As it was opened: only what changed here is saved, so an edit that arrived meanwhile stays.
  private let opened: Note
  init(note: Note) { _note = State(initialValue: note); opened = note }
  var body: some View {
    let isNew = !store.notes.contains { $0.id == note.id }
    SheetChrome(title: isNew ? "New note" : "Note", eyebrow: NoteLinks.label(note, store: store, env: env), width: 560, close: { save(); ws.noteEditor = nil }) {
      VStack(alignment: .leading, spacing: 12) {
        FlowLayout(spacing: 6) {
          ForEach(NoteLinks.links(note, store: store, env: env)) { link in
            NoteLinkChip(link: link, remove: { note.links.removeAll { $0 == link.ref } }, beforeOpen: save)
          }
          AddLinkChip { linking = true }
        }
        .sheet(isPresented: $linking) {
          ItemPicker(title: "Link to", includeEvents: true, pick: { ref in
            note.links.append(ref)
            linking = false
          }, close: { linking = false })
          .doBearAppearance()
        }
        ScrollView {
          MarkdownEditor(text: $note.text, minHeight: 270).padding(.trailing, 2).overlayScroller()
        }
        .frame(height: 300)
        HStack(spacing: 8) {
          Text("Pinned").font(Theme.Font.uiMedium)
          DSSwitch(isOn: $note.pinned)
          Spacer()
          if !isNew {
            Text(NoteEditorPane.edited(note.updatedAt))
              .font(Theme.Font.caption).foregroundStyle(Theme.faint)
          }
        }
      }
    } footer: {
      if !isNew {
        Button("Delete") {
          store.trash(note.id, in: \.noteList, what: "Note")
          ws.noteEditor = nil
        }
        .buttonStyle(.ds(.ghost))
      }
      Spacer()
      Button("Save") { save(); ws.noteEditor = nil }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
    }
    .keepsTyping(note.id, value: note, save: save)
  }
  private func save() {
    // An empty new note isn’t kept; an old one that was cleared is saved as it now is.
    guard let old = store.notes.first(where: { $0.id == note.id }) else {
      if !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { store.upsert(note, in: \.noteList) }
      return
    }
    var new = old
    if note.text != opened.text { new.text = note.text }
    if note.links != opened.links { new.links = note.links }
    if note.pinned != opened.pinned { new.pinned = note.pinned }
    if new != old { store.upsert(new, in: \.noteList) }
  }
}

@MainActor enum NoteLinks {
  /// "Task · Draft chapter 3", "Event · Design review", …
  static func label(_ n: Note, store: DataStore, env: AppEnvironment) -> String? {
    if case .event? = n.links.first { return "Event · " + (n.subjectTitle ?? "Calendar") }
    if let t = store.linkedTask(n.taskId) { return "Task · " + t.title }
    if let b = store.blocks.first(where: { $0.id == n.blockId }) { return "Block · " + b.title }
    if n.eventId != nil { return "Event · " + (n.subjectTitle ?? "Calendar") }
    if let g = store.linkedGoal(n.goalId) { return "Goal · " + g.title }
    if let s = store.sessions.first(where: { $0.id == n.sessionId }) { return "Focus · " + s.title }
    return nil
  }
  /// The series part of an EventKit occurrence id ("<calendarItemIdentifier>/<start>").
  static func series(_ eventId: String?) -> String? { eventId?.components(separatedBy: "/").first }

  /// Notes attached to this thing, and notes from earlier occurrences of the same event or task title.
  static func notes(store: DataStore, taskId: UUID?, blockId: UUID?, eventId: String?, title: String) -> (attached: [Note], earlier: [Note]) {
    let all = store.notes
    let attached = all.filter { n in
      (taskId.map { n.links.contains(.task($0)) } ?? false) || (blockId.map { n.links.contains(.block($0)) } ?? false) || (eventId.map { n.links.contains(.event($0)) } ?? false)
    }
    let ids = Set(attached.map(\.id))
    let key = TitleKey.make(title)
    let series = series(eventId)
    let earlier = all.filter { n in
      guard !ids.contains(n.id) else { return false }
      for link in n.links {
        if case .event(let id) = link, let series, NoteLinks.series(id) == series { return true }
        if case .task(let id) = link, !key.isEmpty, let t = store.task(id), TitleKey.make(t.title) == key { return true }
      }
      if !key.isEmpty, let subject = n.subjectTitle, TitleKey.make(subject) == key { return true }
      return false
    }
    return (attached.sorted { ($0.pinned ? 0 : 1, $1.updatedAt) < ($1.pinned ? 0 : 1, $0.updatedAt) },
            earlier.sorted { $0.createdAt > $1.createdAt })
  }
}

// MARK: - Notes section (task and event detail)

struct NotesSection: View {
  var taskId: UUID?
  var blockId: UUID?
  var eventId: String?
  var title: String
  var goalId: UUID?
  var heading = "Notes"
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @State private var draft = ""
  @State private var typingID = UUID()
  @FocusState private var adding: Bool
  var body: some View {
    let found = NoteLinks.notes(store: store, taskId: taskId, blockId: blockId, eventId: eventId, title: title)
    VStack(alignment: .leading, spacing: 6) {
      if !heading.isEmpty { Text(heading).font(Theme.Font.captionStrong).foregroundStyle(Theme.muted) }
      ForEach(found.attached) { NoteLine(note: $0) }
      HStack(spacing: 6) {
        Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 14)
        TextField("Add a note", text: $draft).textFieldStyle(.plain).font(Theme.Font.ui).focused($adding)
          .onSubmit(add)
        if adding || !draft.isEmpty {
          IconButton("arrow.up.left.and.arrow.down.right", label: "Open editor", size: 20) {
            ws.noteEditor = make(draft)
            draft = ""
          }
        }
      }
      .padding(.vertical, 3)
      if !found.earlier.isEmpty {
        Text("Earlier").font(Theme.Font.caption).foregroundStyle(Theme.faint).padding(.top, 2)
        ForEach(found.earlier.prefix(3)) { NoteLine(note: $0, showDate: true) }
      }
    }
    // There is no button, so clicking away or picking another task keeps the line.
    .keepsTyping(typingID, value: draft, save: add)
    .onDisappear(perform: add)
  }
  private func make(_ text: String) -> Note {
    Note(text: text, taskId: taskId, blockId: blockId, eventId: eventId, subjectTitle: title, goalId: goalId)
  }
  private func add() {
    let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    withAnimation(DS.animation(Theme.Motion.list)) { store.upsert(make(t), in: \.noteList) }
    draft = ""
  }
}

/// A one-line note row that opens the editor.
struct NoteLine: View {
  let note: Note
  var showDate = false
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    Button { ws.noteEditor = note } label: {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: note.pinned ? "pin.fill" : "note.text").font(.system(size: 9.5)).foregroundStyle(Theme.faint).frame(width: 14)
        Text(note.headline.isEmpty ? "Note" : note.headline).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(2)
          .multilineTextAlignment(.leading)
        Spacer(minLength: 4)
        if showDate {
          Text(TimeFormat.date(note.createdAt)).font(Theme.Font.number(11, .regular))
            .foregroundStyle(Theme.faint)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// Pinned notes for a block or meeting that is about to start (focus start sheet, reminder panel).
struct PinnedNotes: View {
  var block: Block?
  var eventId: String?
  var title: String?
  @EnvironmentObject var store: DataStore
  var body: some View {
    let notes = Self.pinned(store: store, block: block, eventId: eventId, title: title)
    if !notes.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(notes.prefix(2)) { n in
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Theme.topThingText).padding(.top, 3)
            MarkdownText(text: n.text, lineLimit: 4)
          }
        }
      }
      .padding(10)
      .background(Theme.topThing, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.topThingLine))
    }
  }
  static func pinned(store: DataStore, block: Block?, eventId: String?, title: String?) -> [Note] {
    let found = NoteLinks.notes(store: store, taskId: block?.taskId, blockId: block?.id, eventId: eventId,
                                title: title ?? block?.title ?? "")
    return (found.attached + found.earlier).filter(\.pinned)
  }
}

// MARK: - Notes screen

/// Notes tab: a list on the left (search, newest first) and the selected note's editor on the right.
struct NotesView: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  @State private var text = ""
  @State private var compact = false

  var body: some View {
    let notes = filtered
    let selected = ws.selectedNote.flatMap { id in store.notes.first { $0.id == id } } ?? (ws.selectedNote == nil ? notes.first : nil)
    HStack(spacing: 0) {
      list(notes, selected: selected?.id)
        .frame(width: compact ? 214 : 290).background(Theme.surface2)
      Hairline(vertical: true)
      Group {
        if let selected {
          NoteEditorPane(note: selected).id(selected.id)
        } else {
          VStack(spacing: 14) {
            EmptyState(symbol: store.notes.isEmpty ? "note.text" : "sidebar.left", title: store.notes.isEmpty ? "No notes yet" : "No note selected")
            Button("New note") { newNote() }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .id(selected?.id)
      .transition(.pageIn(y: 3))
    }
    .onGeometryChange(for: Bool.self) { $0.size.width < 800 } action: { compact = $0 }
    .motion(value: selected?.id)
    .background(Theme.surface)
    .onChange(of: ws.selectedNote) { old, _ in dropIfEmpty(old) }
    .onDisappear { dropIfEmpty(ws.selectedNote) }
  }

  /// Pinned first, then newest first; filtered by the search field.
  private var filtered: [Note] {
    let q = text.trimmingCharacters(in: .whitespaces)
    var notes = store.notes
    if !q.isEmpty {
      let hits = SearchIndex.search("type:note " + q, items: SearchData.items(env), goals: store.goals, now: AppClock.now, calendar: env.calendar, sort: .created)
      let ids = Set(hits.compactMap(\.refId))
      notes = notes.filter { ids.contains($0.id) }
    }
    return notes.sorted { ($0.pinned ? 0 : 1, $1.updatedAt) < ($1.pinned ? 0 : 1, $0.updatedAt) }
  }

  private func list(_ notes: [Note], selected: UUID?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text("Notes").font(Theme.Font.page).tracking(-0.4).foregroundStyle(Theme.ink).fixedSize()
        Spacer(minLength: 8)
        IconButton("square.and.pencil", label: "New note", size: 28) { newNote() }
      }
      .frame(height: Theme.Layout.headerHeight)
      .shellHeaderInset(base: 20)
      .padding(.trailing, 20).padding(.top, Theme.Layout.pageTop).padding(.bottom, 12)
      SearchField(text: $text, prompt: "Search notes", width: nil)
        .padding(.horizontal, 20).padding(.bottom, 10)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            if notes.isEmpty && !store.notes.isEmpty {
              Text("No matching notes").font(Theme.Font.ui).foregroundStyle(Theme.muted)
                .padding(.horizontal, 12).padding(.top, 12)
            }
            ForEach(notes) { n in NoteListRow(note: n, selected: n.id == selected).id(n.id) }
          }
          .padding(.horizontal, 10).padding(.bottom, 16)
        }
        // Reveal explicit navigation without scrolling on each autosave or list reorder.
        .onChange(of: ws.selectedNote, initial: true) { _, id in
          if let id, notes.contains(where: { $0.id == id }) { proxy.scrollTo(id) }
        }
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
  }

  private func newNote() {
    text = ""
    let note = Note(text: "")
    store.upsert(note, in: \.noteList)
    ws.selectedNote = note.id
  }

  /// A new note left blank is discarded when you move away from it.
  private func dropIfEmpty(_ id: UUID?) {
    guard let id, let n = store.notes.first(where: { $0.id == id }),
      n.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, n.appleNoteId == nil else { return }
    store.delete(id, in: \.noteList)
  }
}

/// One note in the Notes list: title and date.
struct NoteListRow: View {
  let note: Note
  let selected: Bool
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    Button { ws.selectedNote = note.id } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(note.headline.isEmpty ? "Untitled" : note.headline).font(Theme.Font.bodyLarge)
            .foregroundStyle(note.headline.isEmpty ? Theme.muted : Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
          Spacer(minLength: 4)
          if note.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Theme.faint).accessibilityLabel("Pinned") }
        }
        Text(TimeFormat.date(note.updatedAt)).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
      }
      .padding(.horizontal, 12).padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(radius: 8, hoverFill: selected ? .clear : Theme.hover))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .contextMenu {
      Button(note.pinned ? "Unpin" : "Pin") { var c = note; c.pinned.toggle(); store.upsert(c, in: \.noteList) }
      Button("Open in window") { ws.noteEditor = note }
      Divider()
      Button("Delete", role: .destructive) {
        if ws.selectedNote == note.id { ws.selectedNote = nil }
        store.trash(note.id, in: \.noteList, what: "Note")
      }
    }
  }
}

/// The Notes tab editor: title, linked-item chips, then the live body in one reading column. Saves as you type.
struct NoteEditorPane: View {
  let note: Note
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  /// The note split into title and body; writing it back gives the same Markdown.
  @State private var doc: NoteDocument
  /// The saved text `doc` started from; the two differ only while there is typing to save.
  @State private var saved: String
  @State private var compact = false
  @State private var linking = false
  @State private var pending: Task<Void, Never>?

  static let readingWidth: CGFloat = 680

  init(note: Note) {
    self.note = note
    _doc = State(initialValue: NoteDocument(note.text))
    _saved = State(initialValue: note.text)
  }

  /// "Edited today", "Edited yesterday", "Edited 2 days ago" — relative to the app clock, never in the future.
  static func edited(_ date: Date, now: Date = AppClock.now, calendar: Calendar = AppCalendar.current) -> String {
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: min(date, now)), to: calendar.startOfDay(for: now)).day ?? 0
    switch days {
    case ...0: return "Edited today"
    case 1: return "Edited yesterday"
    default: return "Edited \(days) days ago"
    }
  }

  var body: some View {
    let current = store.notes.first { $0.id == note.id } ?? note
    let links = NoteLinks.links(current, store: store, env: env)
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          TextField("Title", text: $doc.title, axis: .vertical)
            .textFieldStyle(.plain).font(Theme.Font.page).tracking(-0.3).foregroundStyle(Theme.ink)
            .lineLimit(1...3)
          if current.pinned {
            Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.faint).accessibilityLabel("Pinned")
          }
          Menu {
            Button(current.pinned ? "Unpin" : "Pin") { var c = current; c.pinned.toggle(); store.upsert(c, in: \.noteList) }
            Button("Open in window") { flush(); ws.noteEditor = store.notes.first { $0.id == note.id } }
            Divider()
            Button("Delete", role: .destructive) { pending?.cancel(); ws.selectedNote = nil; store.trash(note.id, in: \.noteList, what: "Note") }
            Divider()
            // Facts about the note, not actions.
            Text(MarkdownEditor.count(doc.body))
            Text(Self.edited(current.updatedAt))
          } label: {
            MoreIcon()
          }
          .iconMenu()
          .accessibilityLabel("Note actions")
        }
        FlowLayout(spacing: 6) {
          ForEach(links) { link in
            NoteLinkChip(link: link, remove: { unlink(link.ref) }, beforeOpen: flush)
          }
          AddLinkChip { linking = true }
        }
        MarkdownEditor(text: $doc.body, placeholder: "Write, or type / for a list", minHeight: 420, showsCount: false)
          .padding(.top, 6)
      }
      .frame(maxWidth: Self.readingWidth, alignment: .leading)
      .padding(.horizontal, compact ? 16 : Theme.Layout.pageGutter).padding(.top, Theme.Layout.pageTop).padding(.bottom, 48)
      .frame(maxWidth: .infinity)
      .overlayScroller()
    }
    .onGeometryChange(for: Bool.self) { $0.size.width < 500 } action: { compact = $0 }
    .onChange(of: doc) { typed() }
    // Changed somewhere else (Apple Notes, its own window, undo): show it, unless there is typing here to save.
    .onChange(of: current.text) { _, now in
      if doc.text == saved { doc = NoteDocument(now) }
      if doc.text == now { saved = now }
    }
    .onDisappear(perform: flush)
    .sheet(isPresented: $linking) {
      ItemPicker(title: "Link to", includeEvents: true, pick: { ref in
        flush()
        var n = store.notes.first { $0.id == note.id } ?? note
        n.links.append(ref)
        store.upsert(n, in: \.noteList)
        linking = false
      }, close: { linking = false })
      .doBearAppearance()
    }
  }

  private func unlink(_ ref: NoteItemRef) {
    guard var n = store.notes.first(where: { $0.id == note.id }) else { return }
    n.links.removeAll { $0 == ref }
    store.upsert(n, in: \.noteList)
  }

  private func typed() {
    guard doc.text != saved else { return }
    // Opened as the newest note, not picked: it stays open when a sync or a search puts another one first.
    if ws.selectedNote == nil { ws.selectedNote = note.id }
    NoteTyping.pending[note.id] = flush
    // A new note’s first words are saved at once: a blank one is discarded when you move on.
    if saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { flush() } else { schedule() }
  }

  private func schedule() {
    pending?.cancel()
    pending = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(600))
      guard !Task.isCancelled else { return }
      flush()
    }
  }

  private func flush() {
    pending?.cancel()
    NoteTyping.pending[note.id] = nil
    guard doc.text != saved, var n = store.notes.first(where: { $0.id == note.id }) else { return }
    saved = doc.text
    guard n.text != doc.text else { return }
    n.text = doc.text
    store.upsert(n, in: \.noteList)
  }
}

/// Typing not saved yet, so quitting right after it loses nothing.
@MainActor enum NoteTyping {
  static var pending: [UUID: () -> Void] = [:]
  static func keep() {
    let saves = pending.values.map { $0 }
    pending = [:]
    for save in saves { save() }
  }
}

extension View {
  /// Saves an editor that is still open when the app quits.
  func keepsTyping<V: Equatable>(_ id: UUID, value: V, save: @escaping () -> Void) -> some View {
    onChange(of: value) { NoteTyping.pending[id] = save }
      .onDisappear { NoteTyping.pending[id] = nil }
  }
}
