import XCTest
import DoBearCore
import DoBearPlanner

final class NoteLinksTests: XCTestCase {
  func testLegacyLinksAndRemoval() throws {
    let id = UUID(), goal = UUID()
    let old = Note(text: "Minutes", taskId: id, goalId: goal)
    let encoded = try JSONEncoder().encode(old)
    XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("linkedItems"))
    var restored = try JSONDecoder().decode(Note.self, from: encoded)
    XCTAssertEqual(restored.links, [.task(id), .goal(goal)])
    restored.links.removeAll()
    XCTAssertNil(restored.taskId)
    XCTAssertNil(restored.goalId)
    XCTAssertTrue(try JSONDecoder().decode(Note.self, from: JSONEncoder().encode(restored)).links.isEmpty)
  }

  func testMultipleLinksSearchAndBacklinks() throws {
    var data = AppData()
    let a = TaskItem(title: "Proofs"), b = TaskItem(title: "Printing")
    data.tasks = [a, b]
    var note = Note(text: "Minutes", taskId: a.id)
    note.links += [.task(b.id), .task(a.id), .habit(UUID()), .milestone(UUID()), .block(UUID()), .goal(UUID())]
    XCTAssertEqual(note.links.count, 6)
    data.noteList = [try JSONDecoder().decode(Note.self, from: JSONEncoder().encode(note))]
    XCTAssertEqual(data.noteList[0].links, note.links)
    let rows = SearchIndex.build(data: data, events: [])
    XCTAssertEqual(rows.filter { $0.kind == .task && $0.hasNotes }.count, 2)
    XCTAssertTrue(rows.contains { $0.kind == .note && $0.body.contains("Printing") })
    note.links.removeFirst()
    XCTAssertEqual(note.taskId, b.id)
  }
}
