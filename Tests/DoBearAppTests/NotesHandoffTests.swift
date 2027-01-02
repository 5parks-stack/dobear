import DoBearCore
import XCTest
@testable import DoBear

@MainActor final class NotesHandoffTests: XCTestCase {
  func testTypingDuringCreationKeepsTheLinkAndTheNewWords() {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let original = Note(text: "Title", now: t)
    var saved = original
    saved.appleNoteId = "created"
    saved.appleNoteSyncedAt = t + 3
    var typing = original
    typing.updatedAt = t + 1
    typing.text += "\nMore words"
    var list = [typing]
    SyncCenter.applyNotes([saved], to: &list, since: [original.id: original])
    let row = AppleNote(id: "created", text: original.text, modifiedAt: t + 3)
    let retry = NotesMerge.plan(local: list, remote: [row], now: t + 10)
    XCTAssertEqual(retry.notes.count, 1)
    XCTAssertEqual(retry.notes[0].text, typing.text)
    XCTAssertTrue(retry.creates.isEmpty)
    XCTAssertEqual(retry.updates, [original.id])
  }
}
