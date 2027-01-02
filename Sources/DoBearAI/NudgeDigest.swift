import Foundation

/// Several reminders at once make one short notification: what matters first, counts for the rest, never a list of everything.
public enum NudgeDigest {
  public static func text(_ batch: [Nudge]) -> (title: String, body: String) {
    guard let first = batch.first else { return ("", "") }
    guard batch.count > 1 else { return (first.title, first.detail) }
    let tasks = batch.filter { $0.kind == .overdueTask }
    let others = batch.filter { $0.kind != .overdueTask && $0.id != first.id }.map(\.title)
    func name(_ n: Nudge) -> String { n.title.hasPrefix("Schedule ") ? String(n.title.dropFirst(9)) : n.title }
    let need = tasks.count == 1 ? tasks[0].title : "\(tasks.count) overdue tasks need a time"
    var title = first.title, lines = [String]()
    if first.kind == .overdueTask, tasks.count > 1 {
      title = need
      let shown = tasks.prefix(2).map(name), left = tasks.count - shown.count
      lines.append(left > 0 ? shown.joined(separator: ", ") + " and \(left) more" : shown.joined(separator: " and "))
    } else if first.kind != .overdueTask, !tasks.isEmpty {
      lines.append(need)
    }
    let room = max(0, 2 - lines.count), left = others.count - room
    lines += others.prefix(room)
    if left > 0 { lines.append("\(left) more on Today") }
    return (title, lines.map { $0.hasSuffix(".") || $0.hasSuffix("?") ? $0 : $0 + "." }.joined(separator: " "))
  }
}
