import XCTest
@testable import DoBearCore

/// Bodies copied from what Notes itself sent back, not from what we expect it to send.
final class RealNotesTextTests: XCTestCase {
    func testRealRepliesReadBackAsWritten() {
        let pairs = [
            ("<div>Quotes &quotx&quot &amp &ltb&gtt&lt/b&gt &ampamp; é</div>\n", "Quotes \"x\" & <b>t</b> &amp; é"),
            ("<div>https://dobear.app/a?b=1&ampc=2</div>\n", "https://dobear.app/a?b=1&c=2"),
            ("<div>One</div>\n<div>Two</div>\n<div><br></div>\n<div>Three</div>\n<div><b><font face=\".AppleSystemUIFontBold\"><span style=\"font-size: 24px\">Head</span></font></b></div>\n<div>after</div>\n<div>- a</div>\n<div>- b</div>\n",
             "One\nTwo\n\nThree\n# Head\nafter\n- a\n- b"),
            ("<div>T</div>\n<ul>\n<li>a</li>\n<li>b &amp c</li>\n</ul>\n<div>after</div>\n", "T\n- a\n- b & c\nafter"),
        ]
        for (html, text) in pairs { XCTAssertEqual(NotesText.markdown(fromHTML: html), text) }
    }

    func testEntitiesWithSemicolonsStillReadOnce() {
        XCTAssertEqual(NotesText.markdown(fromHTML: "<div>a &amp;lt; b &lt; c&nbsp;d</div>"), "a &lt; b < c d")
    }

    func testANoteGarbledByAnOlderVersionIsPutRightFromNotes() {
        let synced = Date(timeIntervalSince1970: 1_800_000_000)
        var note = Note(text: "Link\n\na?b=1&ampc=2", now: synced)
        note.appleNoteId = "n"; note.appleNoteSyncedAt = synced
        let apple = AppleNote(id: "n", text: "Link\na?b=1&c=2", modifiedAt: synced)
        let plan = NotesMerge.plan(local: [note], remote: [apple], now: synced.addingTimeInterval(60))
        XCTAssertEqual(plan.notes[0].text, "Link\na?b=1&c=2")
        XCTAssertTrue(plan.updates.isEmpty)
    }
}
