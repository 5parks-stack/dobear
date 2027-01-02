import AppKit
import Combine
import DoBearCore
import DoBearIntegrations

/// Keeps Apple Calendar, Reminders and Notes in sync, and publishes status for Settings.
/// - Calendar: live events (EKEventStoreChanged), blocks mirrored to the DoBear calendar on every
///   create/move/delete, and mirror events moved in Calendar.app move the block.
/// - Reminders: two-way on launch, on DoBear task changes and Reminders changes (debounced), and every 3 minutes.
/// - Notes: two-way with the Notes "DoBear" folder when turned on; launch, note saves (debounced), every 3 minutes.
@MainActor final class SyncCenter: ObservableObject {
  static let interval: TimeInterval = 180
  private weak var env: AppEnvironment?
  var notesService: AppleNotesService? = AppleScriptNotesService()
  @Published private(set) var calendarAccess: AccessState = .notDetermined
  @Published private(set) var remindersAccess: AccessState = .notDetermined
  @Published private(set) var notesAccess: AccessState = .notDetermined
  @Published private(set) var lastMirror: Date?
  @Published private(set) var lastReminderSync: Date?
  @Published var remindersError: String?
  @Published private(set) var lastNotesSync: Date?
  @Published private(set) var notesBusy = false
  @Published var notesError: String?
  @Published var reminderDeletionReview = SyncDeletionReview()
  @Published private(set) var calendarDeletionReview = SyncDeletionReview()
  @Published private(set) var notesDeletionReview = SyncDeletionReview()
  private var removedMirrorIDs = Set<String>()
  private var reminderReviewListID: String?

  func reminderReview(for listID: String?) -> SyncDeletionReview {
    if reminderReviewListID != listID {
      reminderReviewListID = listID
      reminderDeletionReview = .init()
    }
    return reminderDeletionReview
  }

  func resolveReminderDeletes(allow: Bool) {
    guard let env, !env.syncing else { return }
    reminderDeletionReview.resolve(allow: allow)
    if allow { Task { await env.syncReminders() } }
  }

  func resolveCalendarDeletes(allow: Bool) {
    calendarDeletionReview.resolve(allow: allow)
    if allow { reconcileMirror() }
  }

  func resolveNotesDeletes(allow: Bool) {
    guard !notesBusy else { return }
    notesDeletionReview.resolve(allow: allow)
    if allow { syncNotes() }
  }

  private var mirrorBase: [Block] = []
  /// Blocks the last write to Calendar failed for. They are tried again, and never take the event's old time.
  private var unwritten = Set<UUID>()
  private var mirrorError: String?
  private var bag = Set<AnyCancellable>()
  private let calendarChanges = PassthroughSubject<Void, Never>()
  private let reminderChanges = PassthroughSubject<Void, Never>()

  private(set) var generation = 0
  init(env: AppEnvironment) {
    self.env = env
    env.store.didErase.sink { [weak self] in
      guard let self else { return }
      generation &+= 1
      lastMirror = nil
      mirrorError = nil
      lastReminderSync = nil
      remindersError = nil
      lastNotesSync = nil
      notesError = nil
      notesAgain = false
      // Any requested mirror deletions ran before erase. The remaining events were kept.
      mirrorBase = []
      unwritten = []
      removedMirrorIDs = []
      calendarDeletionReview = .init()
      notesDeletionReview = .init()
      reminderDeletionReview = .init()
    }.store(in: &bag)
  }

  var notesEnabled: Bool { env?.store.settings.syncAppleNotes == true && env?.store.settings.onboardingCompleted == true }

  func start() {
    guard let env, env.store.safeMode == nil else { return }
    let store = env.store
    refreshAccess()
    // Blocks never mirrored (e.g. added while the app was closed) count as new, so launch mirrors them.
    mirrorBase = store.data.blocks.filter { $0.calendarEventId != nil }
    ensureDoBearCalendar()
    reconcileMirror()
    // Calendar: mirror on any block change, wherever it came from (planner, drag, inspector, undo).
    store.$data.map(\.blocks).removeDuplicates().dropFirst()
      .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
      .sink { [weak self] _ in self?.reconcileMirror() }.store(in: &bag)
    calendarChanges.debounce(for: .seconds(1), scheduler: RunLoop.main)
      .sink { [weak self] in self?.pullMirrorTimes() }.store(in: &bag)
    // Reminders: both directions, debounced.
    store.$data.map(\.tasks).removeDuplicates().dropFirst()
      .debounce(for: .seconds(3), scheduler: RunLoop.main)
      .sink { [weak self] _ in self?.env?.backgroundSync() }.store(in: &bag)
    env.remindersService?.onChange { [weak self] in Task { @MainActor in self?.reminderChanges.send() } }
    reminderChanges.debounce(for: .seconds(3), scheduler: RunLoop.main)
      .sink { [weak self] in self?.env?.backgroundSync() }.store(in: &bag)
    // Notes: on save (debounced) and on a timer.
    store.$data.map { $0.notes ?? [] }.removeDuplicates().dropFirst()
      .debounce(for: .seconds(4), scheduler: RunLoop.main)
      .sink { [weak self] _ in self?.syncNotes() }.store(in: &bag)
    Timer.publish(every: Self.interval, on: .main, in: .common).autoconnect()
      .sink { [weak self] _ in self?.refreshAccess(); self?.syncNotes() }.store(in: &bag)
    syncNotes()
    calendarChanges.send()  // events moved in Calendar while DoBear was closed
  }

  func refreshAccess() {
    calendarAccess = env?.calendarService?.calendarAccess() ?? .denied
    if let env, env.calendarService != nil, calendarAccess != .granted { env.clearCalendarData() }
    let had = remindersAccess
    remindersAccess = env?.remindersService?.remindersAccess() ?? .denied
    guard let env, let reminders = env.remindersService, had != remindersAccess else { return }
    // Lists go with the access and come back with it, also while Settings is open.
    let lists = remindersAccess == .granted ? reminders.lists() : []
    if env.lists != lists { env.lists = lists }
  }

  // MARK: Calendar

  /// EKEventStoreChanged: the calendar views refresh themselves; this pulls moved mirror events back.
  func calendarChanged() {
    refreshAccess()
    calendarChanges.send()
  }

  /// Finds or creates the DoBear calendar once access is granted (onboarding may have been skipped).
  func ensureDoBearCalendar() {
    guard let env, env.store.safeMode == nil, let service = env.calendarService, service.calendarAccess() == .granted else { return }
    let existing = env.store.settings.doBearCalendarId
    // EventKit keeps its mirror destination in memory. Rebind even a valid saved ID at launch.
    // Default: a dedicated "DoBear" calendar (found or created). A personal calendar is only used when chosen.
    let preferred = existing
    do {
      let id = try service.ensureDoBearCalendar(existingId: preferred)
      if id != existing { env.store.updateSettings { $0.doBearCalendarId = id } }
    } catch {
      Log.sync.error("Could not prepare the mirror calendar: \(error.localizedDescription, privacy: .public)")
      env.notice = error.localizedDescription
    }
  }

  /// Writes block changes since the last call to the DoBear calendar. Only changes are written:
  /// blocks that existed before the calendar was connected are not copied over.
  func reconcileMirror() {
    guard let env, env.store.safeMode == nil else { return }
    let current = env.store.data.blocks
    guard let service = env.calendarService, service.calendarAccess() == .granted,
      let calendarId = env.store.settings.doBearCalendarId
    else { return }
    var diff = BlockMirror.changes(from: mirrorBase, to: current)
    let liveIDs = Set(current.filter { !$0.isDeleted }.compactMap(\.calendarEventId))
    removedMirrorIDs.formUnion(diff.deletes)
    removedMirrorIDs.subtract(liveIDs)
    let linkedCount = liveIDs.union(removedMirrorIDs).count
    diff.deletes = Array(removedMirrorIDs)
    unwritten = []
    defer {
      let missed = mirrorBase.filter { unwritten.contains($0.id) }
      mirrorBase = env.store.data.blocks.filter { !unwritten.contains($0.id) } + missed
    }
    guard !diff.upserts.isEmpty || !diff.deletes.isEmpty || !calendarDeletionReview.pending.isEmpty else { return }
    let result = BlockMirror.apply(diff, service: service, calendarId: calendarId,
                                   linkedCount: linkedCount, review: calendarDeletionReview)
    calendarDeletionReview = result.review
    unwritten = result.unwritten
    removedMirrorIDs.subtract(result.deleted)
    if !result.eventIds.isEmpty || !result.deleted.isEmpty {
      env.store.mutate(undoable: false) { data in
        for i in data.blocks.indices {
          if let id = result.eventIds[data.blocks[i].id] {
            data.blocks[i].calendarEventId = id
          } else if let id = data.blocks[i].calendarEventId, result.deleted.contains(id), data.blocks[i].isDeleted {
            data.blocks[i].calendarEventId = nil
          }
        }
      }
    }
    if !diff.upserts.isEmpty || !result.deleted.isEmpty { lastMirror = Date() }
    // Said once, not on every retry.
    if let error = result.errors.first, error != mirrorError { env.notice = error }
    mirrorError = result.errors.first
  }

  /// Before erasing everything: removes every calendar event DoBear created for its blocks, so none are left behind
  /// in Apple Calendar (and on other devices). Returns how many could not be removed.
  @discardableResult func removeAllMirrors() -> Int {
    guard let env, let service = env.calendarService, service.calendarAccess() == .granted else { return 0 }
    var failed = 0
    for id in Set(env.store.data.blocks.compactMap(\.calendarEventId)) {
      do { try service.deleteMirror(eventId: id) } catch { failed += 1 }
    }
    mirrorBase = []
    unwritten = []
    removedMirrorIDs = []
    return failed
  }

  func pullMirrorTimes() {
    guard let env, env.store.safeMode == nil, let service = env.calendarService, service.calendarAccess() == .granted else { return }
    reconcileMirror()  // changes made here go out first, or the event's old time would undo them
    let recent = Date().addingTimeInterval(-7 * 86400)
    let linked = env.store.data.blocks.filter { !$0.isDeleted && !unwritten.contains($0.id) && $0.calendarEventId != nil && $0.end > recent }
    guard !linked.isEmpty else { return }
    let times = service.mirrorTimes(eventIds: linked.compactMap(\.calendarEventId))
    let ahead = BlockMirror.ahead(linked, times: times)
    if !ahead.isEmpty {
      // Moved here while Calendar was out of reach (access off, or DoBear closed at once): write those again.
      mirrorBase.removeAll { ahead.contains($0.id) }
      reconcileMirror()
    }
    let moved = BlockMirror.pulled(linked.filter { !ahead.contains($0.id) }, times: times, now: Date())
    guard !moved.isEmpty else { return }
    env.store.mutate(undoable: false) { data in
      for b in moved { if let i = data.blocks.firstIndex(where: { $0.id == b.id }) { data.blocks[i] = b } }
    }
    let movedIDs = Set(moved.map(\.id))
    mirrorBase = mirrorBase.filter { !movedIDs.contains($0.id) } + env.store.data.blocks.filter { movedIDs.contains($0.id) }  // already matches Calendar.app; don't write it back
  }

  var mirroredCount: Int { env?.store.blocks.filter { $0.calendarEventId != nil }.count ?? 0 }
  var linkedTaskCount: Int { env?.store.tasks.filter { $0.reminderId != nil }.count ?? 0 }
  var linkedNoteCount: Int { env?.store.notes.filter { $0.appleNoteId != nil }.count ?? 0 }

  // MARK: Reminders

  func didSyncReminders(error: String?) {
    remindersAccess = env?.remindersService?.remindersAccess() ?? .denied
    remindersError = error
    if error == nil { lastReminderSync = Date() }
  }

  // MARK: Notes

  /// Turning the toggle on is the only path that may show the Automation prompt.
  func setNotesSync(_ enabled: Bool) {
    env?.store.updateSettings { $0.syncAppleNotes = enabled }
    notesError = nil
    guard enabled, let service = notesService else { return }
    notesBusy = true
    Task.detached {
      let state = service.automationAccess(ask: true)
      await MainActor.run {
        self.notesBusy = false
        self.notesAccess = state
        if state == .denied {
          self.env?.store.updateSettings { $0.syncAppleNotes = false }
          self.notesError = AppleScriptNotesService.NotesError.notAllowed.localizedDescription
        } else {
          self.syncNotes()
        }
      }
    }
  }

  private var notesAgain = false

  func syncNotes() {
    guard notesEnabled, let env, env.store.safeMode == nil, let service = notesService else { return }
    guard !notesBusy else { notesAgain = true; return }
    notesAgain = false
    notesBusy = true
    let snapshot = env.store.data.noteList
    let started = generation
    let review = notesDeletionReview
    Task {
      let outcome = await Task.detached(priority: .utility) {
        Result { try NotesMerge.run(service: service, local: snapshot, now: Date(), review: review) }
      }.value
      defer {
        notesBusy = false
        if notesAgain { syncNotes() }
      }
      guard started == generation else { return }
      switch outcome {
      case .failure(let error):
        notesError = error.localizedDescription
        if case AppleScriptNotesService.NotesError.notAllowed = error {
          // Never shown as on while macOS refuses it.
          notesAccess = .denied
          env.store.updateSettings { $0.syncAppleNotes = false }
        }
      case .success(let (merged, softError, review)):
        notesDeletionReview = review
        notesAccess = .granted
        notesError = softError
        lastNotesSync = Date()
        let original = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard merged != snapshot else { return }
        env.store.mutate(undoable: false) { data in
          var list = data.noteList
          Self.applyNotes(merged, to: &list, since: original)
          data.noteList = list
        }
      }
    }
  }

  static func applyNotes(_ merged: [Note], to list: inout [Note], since original: [UUID: Note]) {
    for note in merged {
      if let i = list.firstIndex(where: { $0.id == note.id }) {
        guard let before = original[note.id] else { continue }
        if list[i] == before {
          list[i] = note
        } else if list[i].appleNoteId == before.appleNoteId, let link = note.appleNoteId,
                  link != before.appleNoteId, let synced = note.appleNoteSyncedAt {
          // A create succeeded while the user kept typing. Keep its link, not the older text.
          list[i].appleNoteId = link
          list[i].appleNoteSyncedAt = synced
          list[i].updatedAt = max(list[i].updatedAt, synced + 1)  // Newer than the copy in Notes, so these words are the ones sent.
        }
      } else if original[note.id] == nil {  // new in Notes, not one removed here while the sync ran
        list.append(note)
      }
    }
  }
}
