import Foundation

/// A note as the editor shows it: the first line as the title, the rest as the body. `text` always gives back
/// exactly what went in, heading marker and trailing line breaks included.
public struct NoteDocument: Equatable, Sendable {
    public private(set) var marker: String
    public var title: String
    public private(set) var lineBreak: String
    public var body: String

    public init(_ text: String) {
        let ns = text as NSString
        let newline = ns.range(of: "\n")
        var first = text
        lineBreak = ""
        body = ""
        if newline.location != NSNotFound {
            let windows = newline.location > 0 && ns.character(at: newline.location - 1) == 13
            let end = newline.location - (windows ? 1 : 0)
            first = ns.substring(to: end)
            lineBreak = windows ? "\r\n" : "\n"
            body = ns.substring(from: newline.location + 1)
        }
        marker = first.range(of: #"^#{1,6}\s+"#, options: .regularExpression).map { String(first[$0]) } ?? ""
        title = String(first.dropFirst(marker.count))
    }

    public var text: String {
        marker + title + (lineBreak.isEmpty && !body.isEmpty ? "\n" : lineBreak) + body
    }
}

/// Where Markdown styling goes in plain text. Ranges are UTF-16, as text views count them; the text never changes.
public struct MarkdownSpan: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(Int), bullet, number, check(Bool), divider, bold, italic, code, link(String)
    }
    public var kind: Kind
    /// The styled words, without their markers.
    public var content: NSRange
    /// The markers to dim.
    public var markers: [NSRange]
}

public enum MarkdownSpans {
    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let heading = regex(#"^(#{1,6})[ \t]+"#)
    private static let check = regex(#"^[ \t]*[-*+] \[([ xX])\](?: |$)"#)
    private static let bullet = regex(#"^[ \t]*[-*+][ \t]+"#)
    private static let number = regex(#"^[ \t]*\d{1,4}[.)][ \t]+"#)
    private static let divider = regex(#"^ {0,3}(?:-{3,}|\*{3,}|_{3,})[ \t]*$"#)
    private static let code = regex(#"`([^`]+)`"#)
    private static let link = regex(#"\[([^\[\]]+)\]\(([^()\s]+)\)"#)
    private static let both = regex(#"\*\*\*(?=\S)(.+?)(?<=\S)\*\*\*"#)
    private static let bold = regex(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italic = regex(#"(?<![\*_\w])(\*|_)(?![\*_\s])([^\*]+?)(?<![\*_\s])\1(?![\*_\w])"#)

    public static func parse(_ text: String) -> [MarkdownSpan] {
        let ns = text as NSString
        return parse(ns, in: NSRange(location: 0, length: ns.length))
    }

    /// The spans of every line touching `range`.
    public static func parse(_ ns: NSString, in range: NSRange) -> [MarkdownSpan] {
        var out: [MarkdownSpan] = []
        let all = ns.lineRange(for: range)
        var at = all.location
        while at < NSMaxRange(all) {
            var start = 0, next = 0, end = 0
            ns.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: at, length: 0))
            line(ns.substring(with: NSRange(location: start, length: end - start)) as NSString, offset: start, into: &out)
            guard next > at else { break }
            at = next
        }
        return out
    }

    /// The list or heading marker a line opens with (zero length when none), relative to the line.
    static func prefix(_ line: NSString) -> (kind: MarkdownSpan.Kind, range: NSRange)? {
        let full = NSRange(location: 0, length: line.length)
        let s = line as String
        if let m = heading.firstMatch(in: s, range: full) { return (.heading(m.range(at: 1).length), m.range) }
        if let m = check.firstMatch(in: s, range: full) { return (.check(line.substring(with: m.range(at: 1)) != " "), m.range) }
        if let m = bullet.firstMatch(in: s, range: full) { return (.bullet, m.range) }
        if let m = number.firstMatch(in: s, range: full) { return (.number, m.range) }
        return nil
    }

    private static func line(_ line: NSString, offset: Int, into out: inout [MarkdownSpan]) {
        guard line.length > 0 else { return }
        let full = NSRange(location: 0, length: line.length)
        func moved(_ r: NSRange) -> NSRange { NSRange(location: r.location + offset, length: r.length) }
        if divider.firstMatch(in: line as String, range: full) != nil {
            out.append(.init(kind: .divider, content: moved(full), markers: [moved(full)]))
            return
        }
        var rest = full
        if let p = prefix(line) {
            rest = NSRange(location: p.range.length, length: line.length - p.range.length)
            out.append(.init(kind: p.kind, content: moved(rest), markers: [moved(p.range)]))
        }
        // Code and link targets are blanked out, so markers inside them are never styled.
        let masked = NSMutableString(string: line)
        func blank(_ r: NSRange) { masked.replaceCharacters(in: r, with: String(repeating: "x", count: r.length)) }
        for m in code.matches(in: masked as String, range: rest) {
            let inner = m.range(at: 1)
            out.append(.init(kind: .code, content: moved(inner), markers: ends(m.range, inner).map(moved)))
            blank(m.range)
        }
        for m in link.matches(in: masked as String, range: rest) {
            let inner = m.range(at: 1), url = m.range(at: 2)
            out.append(.init(kind: .link(line.substring(with: url)), content: moved(inner), markers: ends(m.range, inner).map(moved)))
            blank(NSRange(location: NSMaxRange(inner), length: NSMaxRange(m.range) - NSMaxRange(inner)))
        }
        for m in both.matches(in: masked as String, range: rest) {
            let inner = m.range(at: 1), marks = ends(m.range, inner)
            out.append(.init(kind: .bold, content: moved(inner), markers: marks.map(moved)))
            out.append(.init(kind: .italic, content: moved(inner), markers: []))
            marks.forEach(blank)
        }
        for m in bold.matches(in: masked as String, range: rest) {
            let inner = m.range(at: 2), marks = ends(m.range, inner)
            out.append(.init(kind: .bold, content: moved(inner), markers: marks.map(moved)))
            // Spaces, so an italic right inside the bold still counts as its own word.
            marks.forEach { masked.replaceCharacters(in: $0, with: String(repeating: " ", count: $0.length)) }
        }
        for m in italic.matches(in: masked as String, range: rest) {
            let inner = m.range(at: 2)
            out.append(.init(kind: .italic, content: moved(inner), markers: ends(m.range, inner).map(moved)))
        }
    }

    private static func ends(_ outer: NSRange, _ inner: NSRange) -> [NSRange] {
        [NSRange(location: outer.location, length: inner.location - outer.location),
         NSRange(location: NSMaxRange(inner), length: NSMaxRange(outer) - NSMaxRange(inner))]
    }
}

/// One text replacement and where the selection goes afterwards. Text views apply it through their own undo.
public struct MarkdownEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange
    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range; self.replacement = replacement; self.selection = selection
    }
    public func applied(to text: String) -> String { (text as NSString).replacingCharacters(in: range, with: replacement) }
}

public enum MarkdownEdits {
    public enum Line: Sendable {
        case heading, bullet, check
        var prefix: String { switch self { case .heading: "## "; case .bullet: "- "; case .check: "- [ ] " } }
        func matches(_ k: MarkdownSpan.Kind) -> Bool {
            switch (self, k) {
            case (.heading, .heading), (.bullet, .bullet), (.check, .check): true
            default: false
            }
        }
    }

    private struct Piece { var range: NSRange; var text: NSString }
    /// The lines touching `selection`, without their line breaks.
    private static func lines(_ ns: NSString, _ selection: NSRange) -> [Piece] {
        var out: [Piece] = []
        let all = ns.lineRange(for: selection)
        var at = all.location
        repeat {
            var start = 0, next = 0, end = 0
            ns.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: at, length: 0))
            let r = NSRange(location: start, length: end - start)
            out.append(.init(range: r, text: ns.substring(with: r) as NSString))
            if next <= at { break }
            at = next
        } while at < NSMaxRange(all)
        return out
    }

    /// Bold (`**`) or italic (`*`) on or off for the selection, line by line. No selection: opens an empty pair.
    public static func toggle(_ mark: String, in text: String, selection: NSRange) -> MarkdownEdit {
        let ns = text as NSString, n = mark.utf16.count
        guard selection.length > 0 else {
            return .init(range: selection, replacement: mark + mark, selection: NSRange(location: selection.location + n, length: 0))
        }
        // The selected words of each line: no list marker, no outer spaces, no markers of their own.
        var words: [NSRange] = []
        for line in lines(ns, selection) {
            let open = line.range.location + (MarkdownSpans.prefix(line.text)?.range.length ?? 0)
            var a = max(selection.location, open), b = min(NSMaxRange(selection), NSMaxRange(line.range))
            func space(_ i: Int) -> Bool { [32, 9].contains(ns.character(at: i)) }
            while a < b, space(a) { a += 1 }
            while b > a, space(b - 1) { b -= 1 }
            while b - a > 2, ns.character(at: a) == 42, ns.character(at: b - 1) == 42 { a += 1; b -= 1 }
            if b > a { words.append(NSRange(location: a, length: b - a)) }
        }
        guard let first = words.first, let last = words.last else { return .init(range: selection, replacement: ns.substring(with: selection), selection: selection) }
        /// Asterisks hugging the words on both sides, up to three.
        func stars(_ r: NSRange) -> Int {
            var k = 0
            while k < 3, r.location - k - 1 >= 0, NSMaxRange(r) + k < ns.length,
                  ns.character(at: r.location - k - 1) == 42, ns.character(at: NSMaxRange(r) + k) == 42 { k += 1 }
            return k
        }
        let on = words.allSatisfy { n == 2 ? stars($0) >= 2 : stars($0) % 2 == 1 }
        let from = first.location - stars(first), to = NSMaxRange(last) + stars(last)
        var out = "", cursor = from, selectFrom = 0, selectTo = 0
        for r in words {
            let k = stars(r)
            out += ns.substring(with: NSRange(location: cursor, length: r.location - k - cursor))
            let has = n == 2 ? k >= 2 : k % 2 == 1
            let marks = String(repeating: "*", count: on ? k - n : has ? k : k + n)
            out += marks
            if r == first { selectFrom = from + out.utf16.count }
            out += ns.substring(with: r)
            selectTo = from + out.utf16.count
            out += marks
            cursor = NSMaxRange(r) + k
        }
        return .init(range: NSRange(location: from, length: to - from), replacement: out,
                     selection: NSRange(location: selectFrom, length: selectTo - selectFrom))
    }

    /// Heading, list or checklist on or off for every selected line; one kind replaces another.
    public static func toggle(_ kind: Line, in text: String, selection: NSRange) -> MarkdownEdit {
        let ns = text as NSString
        let rows = lines(ns, selection)
        let filled = rows.filter { $0.text.length > 0 }
        let on = !filled.isEmpty && filled.allSatisfy { MarkdownSpans.prefix($0.text).map { kind.matches($0.kind) } ?? false }
        let whole = NSRange(location: rows[0].range.location, length: NSMaxRange(rows[rows.count - 1].range) - rows[0].range.location)
        var out = "", cursor = whole.location, start = selection.location, end = NSMaxRange(selection)
        for row in rows {
            out += ns.substring(with: NSRange(location: cursor, length: row.range.location - cursor))
            cursor = NSMaxRange(row.range)
            guard row.text.length > 0 || rows.count == 1 else { continue }
            let old = MarkdownSpans.prefix(row.text)?.range.length ?? 0
            let lead = on ? "" : kind.prefix
            out += lead + row.text.substring(from: old)
            let delta = lead.utf16.count - old
            // The caret keeps its place in the words (never inside a marker that changed).
            if row.range.location == rows[0].range.location { start = max(row.range.location + lead.utf16.count, start + delta) }
            end += delta
        }
        end = max(start, end)
        return .init(range: whole, replacement: out, selection: NSRange(location: start, length: end - start))
    }

    /// `[words](https://)` with the address selected, or an empty title to fill in when the selection is an address.
    public static func link(in text: String, selection: NSRange) -> MarkdownEdit {
        let words = (text as NSString).substring(with: selection)
        if words.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil {
            return .init(range: selection, replacement: "[title](\(words))", selection: NSRange(location: selection.location + 1, length: 5))
        }
        let title = words.isEmpty ? "title" : words
        let out = "[\(title)](https://)"
        return .init(range: selection, replacement: out,
                     selection: NSRange(location: selection.location + title.utf16.count + 3, length: 8))
    }

    /// Return inside a list: the next item, or out of the list from an empty one. nil: an ordinary line break.
    public static func newline(in text: String, selection: NSRange) -> MarkdownEdit? {
        guard selection.length == 0 else { return nil }
        let ns = text as NSString
        guard let line = lines(ns, selection).first, let p = MarkdownSpans.prefix(line.text),
              selection.location >= line.range.location + p.range.length else { return nil }
        if case .heading = p.kind { return nil }
        if line.text.substring(from: p.range.length).trimmingCharacters(in: .whitespaces).isEmpty {
            return .init(range: line.range, replacement: "", selection: NSRange(location: line.range.location, length: 0))
        }
        var lead = line.text.substring(with: p.range)
        switch p.kind {
        case .check: lead = lead.replacingOccurrences(of: #"\[[xX]\]"#, with: "[ ]", options: .regularExpression)
        case .number:
            let digits = lead.filter(\.isNumber)
            lead = lead.replacingOccurrences(of: digits, with: String((Int(digits) ?? 0) + 1))
        default: break
        }
        return .init(range: selection, replacement: "\n" + lead,
                     selection: NSRange(location: selection.location + 1 + lead.utf16.count, length: 0))
    }

    /// Ticks or unticks the box of the checklist line at `index`; nil when that line has none.
    public static func toggleCheck(in text: String, at index: Int, selection: NSRange) -> MarkdownEdit? {
        let ns = text as NSString
        guard index <= ns.length, let line = lines(ns, NSRange(location: index, length: 0)).first,
              let p = MarkdownSpans.prefix(line.text), case .check(let done) = p.kind else { return nil }
        let box = line.text.range(of: "[", range: p.range).location + 1
        return .init(range: NSRange(location: line.range.location + box, length: 1), replacement: done ? " " : "x", selection: selection)
    }

    /// The "/" being typed at the start of a line, up to the caret: its range and the letters after it.
    public static func slash(in text: String, caret: Int) -> (range: NSRange, query: String)? {
        let ns = text as NSString
        guard caret <= ns.length, let line = lines(ns, NSRange(location: caret, length: 0)).first, caret > line.range.location else { return nil }
        let range = NSRange(location: line.range.location, length: caret - line.range.location)
        let typed = ns.substring(with: range)
        guard typed.hasPrefix("/"), typed.dropFirst().allSatisfy(\.isLetter), typed.count <= 12 else { return nil }
        return (range, String(typed.dropFirst()))
    }
}
