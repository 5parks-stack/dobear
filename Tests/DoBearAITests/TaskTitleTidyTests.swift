import Foundation
import Testing
import DoBearCore
@testable import DoBearAI

@Suite struct TaskTitleTidyTests {
  @Test func shortensLongTitleMovesSentenceAndSetsEstimate() {
    let long = "Do the daily 5-minute workout right after a fixed anchor, such as morning coffee"
    let t = TaskItem(title: long, notes: "Keep it easy.", estimateMinutes: 45)
    let c = TaskTitleTidy.changes([t])
    #expect(c.count == 1)
    #expect(c[0].newTitle == "Do the daily 5-minute workout")
    #expect(TaskTitleTidy.wordCount(c[0].newTitle) <= 6)
    #expect(c[0].newNotes.hasPrefix(long))
    #expect(c[0].newNotes.contains("Keep it easy."))
    #expect(c[0].newEstimate == 5)
  }

  @Test func onlyTouchesTitlesLongerThanEightWords() {
    let tasks = [
      TaskItem(title: "Log each session the same day"),  // 6
      TaskItem(title: "Write a short recap of what worked well"),  // 8
      TaskItem(title: "Move any missed gym day into the same week instead of skipping it", estimateMinutes: 45),
    ]
    let c = TaskTitleTidy.changes(tasks)
    #expect(c.map(\.id) == [tasks[2].id])
    #expect(c[0].newEstimate == 45)  // no duration stated: kept
  }

  @Test func skipsDeletedTasks() {
    var t = TaskItem(title: "Run a 10-minute review: count sessions, note missed days and why")
    t.deletedAt = Date()
    #expect(TaskTitleTidy.changes([t]).isEmpty)
  }

  @Test func applyAndRevertRoundTripIncludingBlocks() {
    var data = AppData()
    let long = "Run a 10-minute review: count sessions, note missed days and why"
    let t = TaskItem(title: long, estimateMinutes: 45)
    data.tasks = [t]
    data.blocks = [Block(title: long, taskId: t.id, start: Date(), end: Date().addingTimeInterval(600))]
    let c = TaskTitleTidy.changes(data.tasks)
    TaskTitleTidy.apply(c, to: &data)
    #expect(data.tasks[0].title == "Run a 10-minute review")
    #expect(data.tasks[0].estimateMinutes == 10)
    #expect(data.tasks[0].notes == long + ".")
    #expect(data.blocks[0].title == "Run a 10-minute review")
    // Idempotent: nothing left to tidy.
    #expect(TaskTitleTidy.changes(data.tasks).isEmpty)
    TaskTitleTidy.revert(c, in: &data)
    #expect(data.tasks[0].title == long)
    #expect(data.tasks[0].notes == "")
    #expect(data.tasks[0].estimateMinutes == 45)
    #expect(data.blocks[0].title == long)
  }

  @Test func revertKeepsLaterRenames() {
    var data = AppData()
    data.tasks = [TaskItem(title: "Pick 4 fixed gym days and times, and block them on the calendar for 6 weeks")]
    let c = TaskTitleTidy.changes(data.tasks)
    TaskTitleTidy.apply(c, to: &data)
    data.tasks[0].title = "Gym days"
    TaskTitleTidy.revert(c, in: &data)
    #expect(data.tasks[0].title == "Gym days")
  }

  @Test func milestonesKeepTheWholePhrase() {
    #expect(TaskText.split("Scoring 80% or more on fresh tests", maxWords: TaskText.maxMilestoneWords).title == "Scoring 80% or more on fresh tests")
    #expect(TaskText.split("Scoring 80% or more on fresh tests").title.split(separator: " ").count == 6)
  }
}
