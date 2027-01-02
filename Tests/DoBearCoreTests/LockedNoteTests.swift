import XCTest
@testable import DoBearCore

/// Notes gives no text for a locked note. What is written in DoBear stays.
final class LockedNoteTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 2_000_000_000)
  private func linked(_ text: String, edited: TimeInterval = 0) -> Note {
    var n = Note(text: text, now: start)
    n.appleNoteId = "a"; n.appleNoteSyncedAt = start; n.updatedAt = start.addingTimeInterval(edited)
    return n
  }
  private func plan(_ note: Note?, _ text: String, locked: Bool) -> NotesMerge.Plan {
    let apple = AppleNote(id: "a", text: text, modifiedAt: start.addingTimeInterval(600), locked: locked)
    return NotesMerge.plan(local: note.map { [$0] } ?? [], remote: [apple], now: start.addingTimeInterval(900))
  }

  func testALockedNoteIsLeftAlone() {
    for (note, text) in [(linked("Diary"), ""), (linked("Diary", edited: 700), ""), (linked("Diary"), "Something else")] {
      let p = plan(note, text, locked: true)
      XCTAssertEqual(p.notes, [note])
      XCTAssertTrue(p.updates.isEmpty && p.creates.isEmpty && p.deletes.isEmpty)
    }
    var gone = linked("Diary"); gone.deletedAt = start.addingTimeInterval(700)
    XCTAssertTrue(plan(gone, "", locked: true).deletes.isEmpty)
    XCTAssertTrue(plan(nil, "Secret", locked: true).notes.isEmpty)
  }

  func testWordsAreNeverReplacedByNothing() {
    XCTAssertEqual(plan(linked("Diary"), "", locked: false).notes.first?.text, "Diary")
    XCTAssertFalse(plan(linked("Diary", edited: 100), "", locked: false).updates.isEmpty)
    XCTAssertEqual(plan(linked("Diary"), "Diary, day two", locked: false).notes.first?.text, "Diary, day two")
  }
}
