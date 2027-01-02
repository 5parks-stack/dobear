import AppKit
import DoBearCore
import SwiftUI

/// 5-, 10-, 15- and 30-minute task tiles at Day and Week widths, open and done, at rest and hovered:
/// the check circle must stay visible and uncovered in every one.
@MainActor enum ShortTilesDemo {
  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let hour: CGFloat = 64
    let start = Calendar.current.startOfDay(for: AppClock.now).addingTimeInterval(9 * 3600)
    func tile(_ minutes: Int, width: CGFloat, done: Bool, hover: Bool) -> some View {
      let block = Block(
        title: "Call the trial shops", start: start, end: start.addingTimeInterval(Double(minutes) * 60),
        completedAt: done ? start : nil)
      let item = CalendarItem(
        id: block.id.uuidString, title: block.title, start: block.start, end: block.end, kind: .task,
        goalIndex: 1, done: done, block: block)
      let h = max(12, CGFloat(minutes) / 60 * hour - 2)
      return CalendarTile(item: item, height: h, width: width, hourHeight: hour, previewHover: hover)
        .frame(width: width, height: h)
    }
    let late = start.addingTimeInterval(3600 + 15 * 60)
    func timed(_ s: Date, _ minutes: Int, width: CGFloat) -> some View {
      let block = Block(title: "Review the mock exam", start: s, end: s.addingTimeInterval(Double(minutes) * 60))
      let item = CalendarItem(id: block.id.uuidString, title: block.title, start: s, end: block.end, kind: .task, goalIndex: 2, block: block)
      let h = CGFloat(minutes) / 60 * hour - 2
      return CalendarTile(item: item, height: h, width: width, hourHeight: hour).frame(width: width, height: h)
    }
    // Narrow week columns: the time label must shrink to fit, never clip.
    let narrow = HStack(alignment: .top, spacing: 12) {
      ForEach([CGFloat(70), 90, 110, 132], id: \.self) { w in
        VStack(spacing: 8) { timed(late, 75, width: w); timed(start, 90, width: w); timed(late, 45, width: w) }
      }
    }.padding(24)
    try render("short-tiles-week-times", AnyView(narrow.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)), CGSize(width: 520, height: 300))
    env.screen = .week
    env.period = .week
    try render("short-tiles-week-1100", AnyView(RootView()), CGSize(width: 1100, height: 720))
    env.period = .today
    for (label, width) in [("day", CGFloat(560)), ("week", CGFloat(132))] {
      let grid = VStack(alignment: .leading, spacing: 18) {
        ForEach([5, 10, 15, 30, 45], id: \.self) { m in
          HStack(alignment: .top, spacing: 16) {
            Text("\(m)m").font(.system(size: 11, weight: .semibold)).frame(width: 30, alignment: .leading)
            tile(m, width: width, done: false, hover: false)
            tile(m, width: width, done: false, hover: true)
            tile(m, width: width, done: true, hover: true)
          }
        }
      }
      .padding(24)
      let size = CGSize(width: 24 * 2 + 30 + 16 * 3 + width * 3, height: 380)
      try render("short-tiles-\(label)", AnyView(grid.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)), size)
    }
  }
}
