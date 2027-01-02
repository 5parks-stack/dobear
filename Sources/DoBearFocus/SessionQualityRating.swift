import Foundation
import DoBearCore

/// Optional 1–5 "how did it feel" rating on the focus result card, stored in the existing feedback records
/// (`AppData.feedbackList`, one `TaskFeedback` per session) so no schema change is needed:
/// the 3-level `rating` gets the nearest match and the exact value rides along as a "Rated N/5" tag,
/// which also reads naturally in feedback history ("Rated 4/5 — worked well").
public enum SessionQualityRating {
  public static let range = 1...5

  public static func tag(_ value: Int) -> String { "Rated \(value)/5" }

  /// 1–2 didn't work, 3 okay, 4–5 worked well.
  public static func feedbackRating(_ value: Int) -> FeedbackRating {
    value <= 2 ? .didntWork : value == 3 ? .okay : .workedWell
  }

  /// The exact rating carried by a feedback record, if any.
  public static func value(of feedback: TaskFeedback) -> Int? {
    for t in feedback.tags {
      guard t.hasPrefix("Rated "), t.hasSuffix("/5") else { continue }
      if let n = Int(t.dropFirst(6).dropLast(2)), range.contains(n) { return n }
    }
    return nil
  }

  /// The live feedback record for a session (newest if there are several).
  public static func record(sessionId: UUID, in list: [TaskFeedback]) -> TaskFeedback? {
    list.filter { $0.sessionId == sessionId && !$0.isDeleted }.max { $0.updatedAt < $1.updatedAt }
  }

  public static func current(sessionId: UUID, in list: [TaskFeedback]) -> Int? {
    record(sessionId: sessionId, in: list).flatMap(consistentValue(of:))
  }

  /// Sets (1–5) or clears (nil) the session's rating in place. Notes and other tags on an existing record are kept;
  /// clearing tombstones the record only if the rating was all it held. Out-of-range values are ignored.
  public static func apply(
    _ value: Int?, session: FocusSession, titleKey: String, to list: inout [TaskFeedback], now: Date = Date()
  ) {
    if let value, !range.contains(value) { return }
    let index = list.indices.filter { list[$0].sessionId == session.id && !list[$0].isDeleted }
      .max { list[$0].updatedAt < list[$1].updatedAt }
    guard let value else {
      guard let i = index, self.value(of: list[i]) != nil else { return }
      list[i].tags.removeAll(where: isRatingTag)
      list[i].updatedAt = now
      if list[i].tags.isEmpty && list[i].note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { list[i].deletedAt = now }
      return
    }
    if let i = index {
      guard self.value(of: list[i]) != value || list[i].rating != feedbackRating(value) else { return }
      list[i].tags.removeAll(where: isRatingTag)
      list[i].tags.insert(tag(value), at: 0)
      list[i].rating = feedbackRating(value)
      list[i].updatedAt = now
    } else {
      list.append(
        TaskFeedback(
          taskId: session.taskId, blockId: session.blockId, sessionId: session.id, goalId: session.goalId,
          title: session.title, titleKey: titleKey, rating: feedbackRating(value), tags: [tag(value)],
          date: session.end ?? now, now: now))
    }
  }

  /// Stars show and save only when session feedback is allowed (Settings → feedback: always or focus only).
  public static func allowed(_ mode: FeedbackCardMode) -> Bool { mode != .never }

  /// The exact value the stars would show for a record, only if it still agrees with the broad rating.
  public static func consistentValue(of feedback: TaskFeedback) -> Int? {
    value(of: feedback).flatMap { feedbackRating($0) == feedback.rating ? $0 : nil }
  }

  /// After the feedback editor saves: keep the exact "Rated N/5" tag only if it still matches the broad rating
  /// the owner picked (e.g. 4 stays under "worked well"); otherwise drop it. Never invents a new exact score.
  /// Notes and every other tag are kept; at most one rating tag remains, first.
  public static func reconcile(_ feedback: inout TaskFeedback) {
    let exact = value(of: feedback)
    feedback.tags.removeAll(where: isRatingTag)
    if let exact, feedbackRating(exact) == feedback.rating { feedback.tags.insert(tag(exact), at: 0) }
  }

  /// Gated `apply`: does nothing when feedback is turned off.
  public static func apply(
    _ value: Int?, session: FocusSession, titleKey: String, mode: FeedbackCardMode, to list: inout [TaskFeedback],
    now: Date = Date()
  ) {
    guard allowed(mode) else { return }
    apply(value, session: session, titleKey: titleKey, to: &list, now: now)
  }

  // MARK: Time of day and note, filled in rather than asked for

  public static let timesOfDay = ["Early", "Morning", "Before lunch", "Afternoon", "Evening", "Late"]

  /// The "Time of day" tag for when the work started.
  public static func timeOfDay(_ date: Date, calendar: Calendar) -> String {
    switch calendar.component(.hour, from: date) {
    case 4..<8: "Early"
    case 8..<11: "Morning"
    case 11..<13: "Before lunch"
    case 13..<17: "Afternoon"
    case 17..<21: "Evening"
    default: "Late"
    }
  }

  /// Stars from the result card: `apply`, with the time of day and the session's note added to the record.
  public static func rate(
    _ value: Int?, session: FocusSession, titleKey: String, mode: FeedbackCardMode, to list: inout [TaskFeedback],
    calendar: Calendar, now: Date = Date()
  ) {
    guard allowed(mode) else { return }
    if value == nil, let i = index(sessionId: session.id, in: list) {
      // What was only filled in goes with the stars, so clearing them leaves nothing behind.
      list[i].tags.removeAll { $0 == timeOfDay(session.start, calendar: calendar) }
      if list[i].note == clean(session.note) { list[i].note = "" }
    }
    apply(value, session: session, titleKey: titleKey, to: &list, now: now)
    guard value != nil, let i = index(sessionId: session.id, in: list) else { return }
    if !list[i].tags.contains(where: timesOfDay.contains) { list[i].tags.append(timeOfDay(session.start, calendar: calendar)) }
    if list[i].note.isEmpty { list[i].note = clean(session.note) }
  }

  /// The card's note is one text: an edit reaches the feedback too, unless that says something else.
  public static func noteChanged(from old: String?, to new: String?, sessionId: UUID, in list: inout [TaskFeedback], now: Date = Date()) {
    guard let i = index(sessionId: sessionId, in: list), list[i].note.isEmpty || list[i].note == clean(old), list[i].note != clean(new)
    else { return }
    list[i].note = clean(new)
    list[i].updatedAt = now
  }

  public static func toggle(_ tag: String, sessionId: UUID, in list: inout [TaskFeedback], now: Date = Date()) {
    guard let i = index(sessionId: sessionId, in: list) else { return }
    if list[i].tags.contains(tag) { list[i].tags.removeAll { $0 == tag } } else { list[i].tags.append(tag) }
    list[i].updatedAt = now
  }

  private static func index(sessionId: UUID, in list: [TaskFeedback]) -> Int? {
    record(sessionId: sessionId, in: list).flatMap { found in list.firstIndex { $0.id == found.id } }
  }
  private static func clean(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Spoken value for the rating control.
  public static func accessibilityValue(_ value: Int?) -> String {
    guard let value else { return "Not rated" }
    return "\(value) of 5"
  }

  private static func isRatingTag(_ t: String) -> Bool {
    t.hasPrefix("Rated ") && t.hasSuffix("/5")
  }
}
