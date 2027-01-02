import DoBearCore
import DoBearPlanner
import SwiftUI

/// What a detail sheet shows. Opened from search (Enter), lists and context menus.
enum DetailTarget: Hashable, Identifiable {
  case task(UUID), block(UUID), event(String), goal(UUID), milestone(UUID), note(UUID), journal(UUID), feedback(UUID)
  var id: String {
    switch self {
    case .task(let i): "task:\(i)"
    case .block(let i): "block:\(i)"
    case .event(let i): "event:\(i)"
    case .goal(let i): "goal:\(i)"
    case .milestone(let i): "milestone:\(i)"
    case .note(let i): "note:\(i)"
    case .journal(let i): "journal:\(i)"
    case .feedback(let i): "feedback:\(i)"
    }
  }
  init?(_ item: SearchItem) {
    switch item.kind {
    case .task, .reminder: guard let id = item.refId else { return nil }; self = .task(id)
    case .block: guard let id = item.refId else { return nil }; self = .block(id)
    case .event: guard let id = item.eventId else { return nil }; self = .event(id)
    case .goal: guard let id = item.refId else { return nil }; self = .goal(id)
    case .milestone: guard let id = item.refId else { return nil }; self = .milestone(id)
    case .note: guard let id = item.refId else { return nil }; self = .note(id)
    case .journal: guard let id = item.refId else { return nil }; self = .journal(id)
    case .feedback: guard let id = item.refId else { return nil }; self = .feedback(id)
    }
  }
}

/// The thing feedback is being added for.
struct FeedbackTarget: Identifiable, Hashable {
  let id = UUID()
  var title: String
  var taskId: UUID?
  var blockId: UUID?
  var sessionId: UUID?
  var goalId: UUID?
  /// Edit an existing entry instead of adding one.
  var existing: UUID?
}

/// "See all N" history for a title (and its goal).
struct HistoryTarget: Identifiable, Hashable {
  let id = UUID()
  var title: String
  var goalId: UUID?
}

/// Round-5 UI state shared across screens: search, detail sheets, feedback and the journal editor.
@MainActor final class Workspace: ObservableObject {
  static let shared = Workspace()
  @Published var searchOpen = false
  /// Seed for the search field when it opens (e.g. a smart list query).
  @Published var searchSeed = ""
  /// Query of the Tasks screen; smart lists set it.
  @Published var taskQuery = "is:open"
  @Published var detail: DetailTarget?
  @Published var feedback: FeedbackTarget?
  @Published var history: HistoryTarget?
  @Published var journalEditor: Reflection?
  @Published var noteEditor: Note?
  /// The full "New task" sheet (⌘N). The seed carries the list it opens in.
  @Published var newTask: NewTaskSeed?
  /// The compact "New event" sheet (New › Event, ⌥⌘N).
  @Published var newEvent: NewEventSeed?
  /// New › Protected time, the calendar toolbar shield, or a block's "Make protected".
  @Published var newProtected: ProtectedSeed?
  /// The task shown in the Tasks inspector (right pane). nil = closed.
  @Published var inspectedTask: UUID?
  /// The note selected in the Notes tab.
  @Published var selectedNote: UUID?
  /// New › List: the Tasks rail shows its name prompt.
  @Published var newListPrompt = false

  /// Opens a task in the Tasks tab, in the right pane beside a list it is on (`list` picks which). Over an open window
  /// it shows as a window too, so what was open stays open.
  func openTask(_ id: UUID, list: String? = nil, env: AppEnvironment) {
    if env.sheet != nil || detail != nil || journalEditor != nil || noteEditor != nil {
      detail = .task(id)
    } else if env.screen == .tasks {
      withAnimation(DS.animation(Theme.Motion.drawer)) { inspectedTask = id }
    } else {
      taskQuery = ""
      UserDefaults.standard.set(list ?? TaskRailKey.home(of: id, env: env), forKey: TasksPrefs.list)
      withAnimation(DS.animation(Theme.Motion.spring)) { env.screen = .tasks }
      // After the screen switch, which clears the right pane.
      DispatchQueue.main.async { self.inspectedTask = id }
    }
  }

  func open(_ item: SearchItem) {
    searchOpen = false
    detail = DetailTarget(item)
  }

  func openSmartList(_ list: SmartList, env: AppEnvironment) {
    taskQuery = list.query
    // Smart lists filter across every task, so the rail shows no selection.
    UserDefaults.standard.set(TaskRailKey.all, forKey: TasksPrefs.list)
    withAnimation(DS.animation(Theme.Motion.spring)) { env.screen = .tasks }
  }

  /// Whether the "Add feedback" affordance shows for this kind of thing.
  static func feedbackAllowed(_ store: DataStore, session: Bool = false) -> Bool {
    switch store.settings.feedbackMode {
    case .always: true
    case .focusOnly: session
    case .never: false
    }
  }
}

// MARK: - Root overlays and shortcuts

struct WorkspaceOverlays: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  func body(content: Content) -> some View {
    content
      // ⌘K, ⌘N, ⌥⌘N and ⇧⌘J live in the menu bar (RootView commands).
      .overlay(alignment: .top) {
        if ws.searchOpen {
          ZStack(alignment: .top) {
            Theme.scrim.opacity(0.45).ignoresSafeArea().onTapGesture { ws.searchOpen = false }
            SearchPanel().padding(.top, 72)
          }
          .transition(.opacity)
        }
      }
      .animation(DS.animation(Theme.Motion.surface), value: ws.searchOpen)
      .background { Color.clear.sheet(item: $ws.detail) { ItemDetailSheet(target: $0).doBearAppearance() } }
      .background { Color.clear.sheet(item: $ws.feedback) { FeedbackCard(target: $0).doBearAppearance() } }
      .background { Color.clear.sheet(item: $ws.history) { FeedbackHistorySheet(target: $0).doBearAppearance() } }
      .background { Color.clear.sheet(item: $ws.journalEditor) { JournalEditor(entry: $0).doBearAppearance() } }
      .background { Color.clear.sheet(item: $ws.newTask) { NewTaskSheet(seed: $0).doBearAppearance() } }
      .background { Color.clear.sheet(item: $ws.newEvent) { NewEventSheet(seed: $0).doBearAppearance() } }
      .background { Color.clear.sheet(item: $ws.newProtected) { ProtectedTimeSheet(seed: $0).doBearAppearance() } }
      .background { Color.clear.sheet(item: $ws.noteEditor) { NoteEditorSheet(note: $0).doBearAppearance() } }
  }
}

extension View {
  func workspaceOverlays() -> some View { modifier(WorkspaceOverlays()) }
}

/// ⌘⇧J: a quick journal note from anywhere.
struct JournalNoteSheet: View {
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    SheetChrome(title: "Journal note", width: 480, close: { env.sheet = nil }) {
      JournalComposer(placeholder: "What happened?")
    } footer: {
      Spacer()
      Button("Done") { env.sheet = nil }.buttonStyle(.ds(.secondary))
    }
  }
}
