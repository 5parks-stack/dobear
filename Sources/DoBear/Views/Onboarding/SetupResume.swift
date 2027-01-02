import DoBearCore
import DoBearPlanner
import Foundation

/// Setup can be left at any step and picked up later, with the app used in between. The draft is brought in line with
/// the store before setup shows it, so carrying on never deletes, restores or overwrites the user's own work.
extension SeasonJourney {
  /// The start, end and length a season already had, so setup only changes its dates when the user does.
  struct Span: Codable, Equatable { var start: Date, end: Date, weeks: Int }

  /// `since`: when the draft was last saved. Records changed after it were edited in the app, and the app's version wins.
  mutating func rejoin(_ d: AppData, since: Date, today: Date) {
    let seasons = d.seasons.filter { !$0.isDeleted }
    var written = committed ?? []
    let changed = since.addingTimeInterval(1)

    // The season: the one setup made, else one the user made meanwhile.
    let own = seasons.first { $0.id == seasonID }
    let other = mode == .firstTime ? (seasons.first { $0.start <= today && today < $0.end } ?? seasons.max { $0.start < $1.start }) : nil
    if let s = own ?? other {
      if own == nil && written.contains(seasonID) { step = min(step, .promise) }
      seasonID = s.id
      let length = max(1, Int((s.end.timeIntervalSince(s.start) / (7 * 86400)).rounded()))
      // The draft may be ahead of the saved season: changed in setup and left before Continue.
      if own == nil || s.updatedAt > changed { seasonTitle = s.title; start = s.start; weeks = length }
      span = Span(start: s.start, end: s.end, weeks: length)
      if let typed = notDoing {
        let kept = s.limits
        notDoing = (kept + Season.limits(from: typed).filter { !kept.contains($0) }).joined(separator: "\n")
      }
    } else {
      if written.contains(seasonID) {
        seasonID = UUID()
        step = min(step, .promise)
      }
      start = max(start, today)
      span = nil
    }

    // Goals deleted, finished, archived or moved in the app leave the draft, and setup no longer owns them.
    let records = Dictionary(d.goals.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let liveSeasons = Set(seasons.map(\.id))
    var gone = Set<UUID>()
    for i in goals.indices {
      let id = goals[i].id
      guard let g = records[id], !g.isDeleted else {
        if written.contains(id) || goals[i].isCarried { gone.insert(id) }
        continue
      }
      let moved = written.contains(id) && g.seasonId.map { $0 != seasonID && liveSeasons.contains($0) } == true
      if g.archived || g.isCompleted || moved { gone.insert(id); continue }
      if g.updatedAt > changed { goals[i].take(g) }
    }
    goals.removeAll { gone.contains($0.id) }
    carry.removeAll { c in records[c.id].map(\.isDeleted) ?? true }
    written.subtract(gone)

    // Set times changed or removed in the app stay that way.
    commitments = commitments?.compactMap { c in
      var c = c
      if gone.contains(c.id) { return nil }
      guard let rule = d.protectedRules?.first(where: { $0.id == c.rule }) else { return c }
      if rule.isDeleted { c.days = [] } else { c.days = rule.weekdays; c.startMinute = rule.startMinute; c.endMinute = rule.endMinute }
      c.title = goals.first { $0.id == c.id }?.title ?? c.title
      return c
    }

    // Milestones and tasks, the same way.
    let marks = Dictionary(d.milestones.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let work = Dictionary(d.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    milestones = milestones.compactMap { draft in
      var m = draft
      let record = marks[m.id].flatMap { $0.isDeleted ? nil : $0 }
      if gone.contains(m.goalID) || (written.contains(m.id) && record?.goalId != m.goalID) {
        written.remove(m.id)
        written.subtract(m.tasks.map(\.id))
        return nil
      }
      if let record, record.updatedAt > changed {
        m.title = record.title
        m.weight = record.weight
        if let due = record.dueDate {
          let days = AppCalendar.current.dateComponents([.day], from: start, to: due).day ?? 0
          m.dueWeek = min(weeks, max(1, days / 7 + 1))
          m.savedDue = due
          m.savedWeek = m.dueWeek
        }
      }
      m.tasks = m.tasks.compactMap { draft in
        var t = draft
        guard written.contains(t.id) else { return t }
        guard let record = work[t.id], !record.isDeleted, record.milestoneId == m.id else {
          written.remove(t.id)
          return nil
        }
        if record.updatedAt > changed {
          t.title = record.title
          t.minutes = record.estimateMinutes
          t.note = nil
        }
        return t
      }
      return m
    }

    // Goals added in the app join the plan and keep their own milestones.
    let known = Set(goals.map(\.id)).union(carry.map(\.id)).union(gone).union(written)
    for g in d.goals where !g.isDeleted && !g.archived && !g.isCompleted && !known.contains(g.id) {
      let loose = mode == .firstTime && !(g.seasonId.map(liveSeasons.contains) ?? false)
      guard g.seasonId == seasonID || loose else { continue }
      var draft = DraftGoal(id: g.id, title: g.title)
      draft.take(g)
      goals.append(draft)
      carry.append(CarryChoice(id: g.id, title: g.title, colour: g.colorIndex, openMilestones: d.openMilestones(g.id)))
    }

    committed = written
    if !planKept { plan = nil }
    // Left while the Coach was still reading: ask again.
    if step == .questions && questions.isEmpty { scanned = false }
    if step == .goals && milestones.isEmpty { planned = false }
  }
}

extension DraftGoal {
  /// The saved goal's own values. It counts as carried, so setup leaves its measure and notes alone.
  mutating func take(_ g: Goal) {
    title = g.title
    colour = g.colorIndex
    why = g.whyText
    priority = g.priority
    kind = g.kind
    weeklyHours = g.weeklyHours
    if let r = g.weekRhythm {
      weekSessions = r.sessions
      sessionLength = r.minutes
      sessionDays = r.days
      preferredTime = r.time.flatMap(FirstWeekPlanner.Timing.init(rawValue:))
    } else if g.weeklyHours != nil {
      // Hours the goal already has win over the sessions its name would suggest.
      weekSessions = 0
    }
    doneDefinition = g.doneDefinition
    obstacles = g.obstacles
    isSupportArea = g.isSupportArea
    resultDue = g.resultDue
    target = g.targetValue
    unit = g.unit ?? ""
    measure = g.progressMeasure
    carried = true
  }
}

extension AppData {
  func openMilestones(_ goal: UUID) -> Int { milestones.filter { $0.goalId == goal && !$0.isDeleted && !$0.isDone }.count }
}

private func min(_ a: OnboardingStep, _ b: OnboardingStep) -> OnboardingStep { a.rawValue < b.rawValue ? a : b }

/// The setup draft beside the store. It exists from the moment setup opens until it is finished.
@MainActor enum SetupDraft {
  static func url(_ store: DataStore) -> URL {
    store.fileURL.deletingLastPathComponent().appendingPathComponent("season-setup.json")
  }
  static func exists(_ store: DataStore) -> Bool { FileManager.default.fileExists(atPath: url(store).path) }
  static func remove(_ store: DataStore) { try? FileManager.default.removeItem(at: url(store)) }
  static func savedAt(_ store: DataStore) -> Date {
    (try? FileManager.default.attributesOfItem(atPath: url(store).path)[.modificationDate] as? Date) ?? .distantPast
  }
}
