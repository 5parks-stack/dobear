@testable import DoBearCore
import XCTest

final class NoteDocumentTests: XCTestCase {
    func testMarkdownInEqualsMarkdownOut() {
        for text in ["", "\n", "Title", "# Title", "Title\n", "# Title\n\n", "## Two\nBody", "#tag first\nBody", "\n\nBody after blanks",
                     "Title\r\nWindows\r\n", "#  Wide marker\n- [x] a\n- [ ] b\n\n---\n", "🐻 Bear\n👩‍👩‍👧 family **bold**\n", "# \nEmpty title"] {
            XCTAssertEqual(NoteDocument(text).text, text, "\(text.debugDescription)")
        }
    }

    func testTitleAndBody() {
        var d = NoteDocument("# Release\nNotes")
        XCTAssertEqual(d.title, "Release")
        XCTAssertEqual(d.body, "Notes")
        d.title = "Launch"
        XCTAssertEqual(d.text, "# Launch\nNotes")
        var plain = NoteDocument("Title")
        plain.body = "More"
        XCTAssertEqual(plain.text, "Title\nMore")
    }

    private func words(_ text: String, _ kind: MarkdownSpan.Kind) -> [String] {
        MarkdownSpans.parse(text).filter { $0.kind == kind }.map { (text as NSString).substring(with: $0.content) }
    }

    func testSpans() {
        let text = "## Before *Friday*\n🐻 **front door** and *every* pause\n- [x] Export\n- [ ] Fix\n- Item\n2. Two\n---\n[beta](https://a.b/c_d_e) `**not bold**` snake_case_name 2 * 3 * 4"
        XCTAssertEqual(words(text, .heading(2)), ["Before *Friday*"])
        XCTAssertEqual(words(text, .italic), ["Friday", "every"])
        XCTAssertEqual(words(text, .bold), ["front door"])
        XCTAssertEqual(words(text, .check(true)), ["Export"])
        XCTAssertEqual(words(text, .check(false)), ["Fix"])
        XCTAssertEqual(words(text, .bullet), ["Item"])
        XCTAssertEqual(words(text, .number), ["Two"])
        XCTAssertEqual(words(text, .divider), ["---"])
        XCTAssertEqual(words(text, .link("https://a.b/c_d_e")), ["beta"])
        XCTAssertEqual(words(text, .code), ["**not bold**"])
        XCTAssertEqual(words("***both***", .bold), ["both"])
        XCTAssertEqual(words("***both***", .italic), ["both"])
        XCTAssertEqual(words("**a *b* c**", .italic), ["b"])
        XCTAssertEqual(words("#tag", .heading(1)), [])
    }

    func testEveryRangeIsInsideTheText() {
        let text = "# \n**\n*\n- \n- [ ]\n[](x)\n****\n🐻**👩‍👩‍👧**\n"
        let length = (text as NSString).length
        for s in MarkdownSpans.parse(text) { for r in [s.content] + s.markers { XCTAssertLessThanOrEqual(NSMaxRange(r), length) } }
    }

    private func range(_ text: String, _ words: String) -> NSRange { (text as NSString).range(of: words) }

    func testBoldAndItalicToggle() {
        let text = "Say hello now"
        let on = MarkdownEdits.toggle("**", in: text, selection: range(text, "hello"))
        let bold = on.applied(to: text)
        XCTAssertEqual(bold, "Say **hello** now")
        XCTAssertEqual((bold as NSString).substring(with: on.selection), "hello")
        XCTAssertEqual(MarkdownEdits.toggle("**", in: bold, selection: on.selection).applied(to: bold), text)
        XCTAssertEqual(MarkdownEdits.toggle("**", in: bold, selection: range(bold, "**hello**")).applied(to: bold), text)
        let both = MarkdownEdits.toggle("*", in: bold, selection: on.selection)
        XCTAssertEqual(both.applied(to: bold), "Say ***hello*** now")
        XCTAssertEqual(MarkdownEdits.toggle("**", in: both.applied(to: bold), selection: both.selection).applied(to: both.applied(to: bold)), "Say *hello* now")
        let list = "- [ ] one\n\n- two "
        XCTAssertEqual(MarkdownEdits.toggle("**", in: list, selection: NSRange(location: 0, length: (list as NSString).length)).applied(to: list),
                       "- [ ] **one**\n\n- **two** ")
        XCTAssertEqual(MarkdownEdits.toggle("**", in: "a ", selection: NSRange(location: 2, length: 0)),
                       MarkdownEdit(range: NSRange(location: 2, length: 0), replacement: "****", selection: NSRange(location: 4, length: 0)))
    }

    func testLineKinds() {
        let text = "one\ntwo"
        let all = NSRange(location: 0, length: 7)
        let checks = MarkdownEdits.toggle(.check, in: text, selection: all).applied(to: text)
        XCTAssertEqual(checks, "- [ ] one\n- [ ] two")
        let whole = NSRange(location: 0, length: (checks as NSString).length)
        XCTAssertEqual(MarkdownEdits.toggle(.bullet, in: checks, selection: whole).applied(to: checks), "- one\n- two")
        XCTAssertEqual(MarkdownEdits.toggle(.check, in: checks, selection: whole).applied(to: checks), text)
        let empty = MarkdownEdits.toggle(.heading, in: "", selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(empty.applied(to: ""), "## ")
        XCTAssertEqual(empty.selection, NSRange(location: 3, length: 0))
    }

    func testReturnContinuesAndLeavesLists() {
        func enter(_ text: String) -> String? {
            MarkdownEdits.newline(in: text, selection: NSRange(location: (text as NSString).length, length: 0))?.applied(to: text)
        }
        XCTAssertEqual(enter("- [x] a"), "- [x] a\n- [ ] ")
        XCTAssertEqual(enter("9. a"), "9. a\n10. ")
        XCTAssertEqual(enter("- a\n- "), "- a\n")
        XCTAssertNil(enter("## a"))
        XCTAssertNil(enter("plain"))
    }

    func testCheckLinkAndSlash() {
        let text = "x\n- [ ] a"
        let here = NSRange(location: 0, length: 0)
        let ticked = MarkdownEdits.toggleCheck(in: text, at: 4, selection: here)!.applied(to: text)
        XCTAssertEqual(ticked, "x\n- [x] a")
        XCTAssertEqual(MarkdownEdits.toggleCheck(in: ticked, at: 4, selection: here)!.applied(to: ticked), text)
        XCTAssertNil(MarkdownEdits.toggleCheck(in: text, at: 0, selection: here))
        let link = MarkdownEdits.link(in: "see docs", selection: NSRange(location: 4, length: 4))
        XCTAssertEqual(link.applied(to: "see docs"), "see [docs](https://)")
        XCTAssertEqual(link.selection, NSRange(location: 11, length: 8))
        XCTAssertEqual(MarkdownEdits.link(in: "https://a.b", selection: NSRange(location: 0, length: 11)).replacement, "[title](https://a.b)")
        XCTAssertEqual(MarkdownEdits.slash(in: "a\n/he", caret: 5)?.query, "he")
        XCTAssertNil(MarkdownEdits.slash(in: "and/or", caret: 6))
        XCTAssertNil(MarkdownEdits.slash(in: "/usr/bin", caret: 8))
    }
}
