import XCTest
@testable import DoBearCore
@testable import DoBearPlanner

/// Text nobody would think of typing, through everything that reads text: no crash, nothing lost, nothing out of range.
/// `DOBEAR_ODD_RUNS` asks for more.
final class OddTextTests: XCTestCase {
    private struct Dice { var s: UInt64
        mutating func next(_ n: Int) -> Int { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Int(s % UInt64(max(1, n))) } }
    private let bits = ["call", "Mum", "tomorrow", "at", "5pm", "17:30", "25:99", "3", "0", "99999999999999999999", "min", "1h", "-", "- [ ] ", "- [x] ", "* ", "1. ",
        "# ", "## ", "**", "*", "_", "__", "`", "[", "](", ")", "https://a.b/c?d=e#f", "\n", "\r\n", "\t", " ", "  ", "/", "/li", "---", "next", "monday", "every", "weekday",
        "for", "in", "2", "hours", "30/2", "2026-02-30", "nov-31", "due:", "due<", "on:", "due:fri..mon", "dur<", "dur:1e400h", "dur<nanh", "mood:9", "#", "#deep", "is:done", "type:s", "goal:", "..", "🎂", "👨‍👩‍👧", "é", "e\u{301}", "اتصل", "明日",
        "<b>", "&amp;", "&", ";", "“", "’", "!", "!!", "?", "@", "~", "2.5h", "½", "noon", "midnight", "tonight", "12am", "0:00", "24:00", "until", "by", "before", "after", "31st", "feb"]
    private func text(_ r: inout Dice) -> String {
        (0..<(1 + r.next(9))).map { _ in bits[r.next(bits.count)] + (r.next(3) > 0 ? " " : "") }.joined()
    }

    func testOddTextEverywhere() {
        let runs = Int(ProcessInfo.processInfo.environment["DOBEAR_ODD_RUNS"] ?? "") ?? 3000
        let cal = AppCalendar.current
        var shown = 0
        func bad(_ what: String, _ s: String) { shown += 1; if shown < 25 { XCTFail("\(what): \(s.debugDescription)") } }
        for n in 1...runs {
            var r = Dice(s: UInt64(n) &* 0x9E37_79B9_7F4A_7C15 | 1)
            let s = text(&r), ns = s as NSString
            let now = Date(timeIntervalSince1970: 1_798_000_000 + Double(r.next(60_000_000)))
            let p = QuickCaptureParser.parse(s, now: now, calendar: cal)
            if let m = p.durationMinutes, !(1...60_000).contains(m) { bad("length \(m)", s) }
            if let d = p.date, abs(d.timeIntervalSince(now)) > 5 * 366 * 86_400 { bad("date \(d)", s) }
            if p.title != p.title.trimmingCharacters(in: .whitespacesAndNewlines) { bad("title has loose spaces \(p.title.debugDescription)", s) }
            let q = SearchQuery.parse(s, now: now, calendar: cal)
            if let a = q.filter.due { _ = a.contains(now, now: now, calendar: cal); _ = a.label; _ = a.token }
            if NoteDocument(s).text != s { bad("note changed by reading it", s) }
            for span in MarkdownSpans.parse(s) where NSMaxRange(span.content) > ns.length || span.markers.contains(where: { NSMaxRange($0) > ns.length }) { bad("style out of range", s) }
            let at = ns.length == 0 ? 0 : r.next(ns.length + 1), sel = NSRange(location: at, length: r.next(ns.length - at + 1))
            var edits: [(String, MarkdownEdit?)] = [("bold", MarkdownEdits.toggle("**", in: s, selection: sel)), ("italic", MarkdownEdits.toggle("*", in: s, selection: sel)),
                ("link", MarkdownEdits.link(in: s, selection: sel)), ("return", MarkdownEdits.newline(in: s, selection: NSRange(location: at, length: 0))),
                ("tick", MarkdownEdits.toggleCheck(in: s, at: at, selection: sel))]
            for k in [MarkdownEdits.Line.heading, .bullet, .check] { edits.append(("\(k)", MarkdownEdits.toggle(k, in: s, selection: sel))) }
            for (name, e) in edits { if let e {
                guard NSMaxRange(e.range) <= ns.length else { bad("\(name) range", s); continue }
                let out = e.applied(to: s) as NSString
                if NSMaxRange(e.selection) > out.length { bad("\(name) selection \(e.selection) past \(out.length), from \(sel)", s) }
            } }
            if let t = MarkdownEdits.toggleCheck(in: s, at: at, selection: sel) {
                let once = t.applied(to: s)
                if let back = MarkdownEdits.toggleCheck(in: once, at: at, selection: sel)?.applied(to: once), back != s, !s.contains("[X]") { bad("ticking twice changed it", s) }
            }
            // A note goes to Apple Notes and back without growing or losing words.
            let words = { (x: String) in x.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined() }
            let once = NotesText.markdown(fromHTML: NotesText.html(fromMarkdown: s))
            if words(once) != words(s) { bad("note lost words: \(once.debugDescription)", s) }
            let twice = NotesText.markdown(fromHTML: NotesText.html(fromMarkdown: once))
            if twice != once { bad("note keeps changing: \(once.debugDescription) then \(twice.debugDescription)", s) }
        }
    }

    /// Lines broken the Windows way are still lines.
    func testWindowsLineBreaks() {
        let text = "Shopping\r\nMilk\r\n# Later"
        XCTAssertEqual(Note(text: text).headline, "Shopping")
        XCTAssertEqual(NotesText.markdown(fromHTML: NotesText.html(fromMarkdown: text)), "Shopping\nMilk\n# Later")
    }
}
