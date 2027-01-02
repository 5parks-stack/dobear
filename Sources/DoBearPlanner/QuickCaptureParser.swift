import Foundation
import DoBearCore

/// UTF-16 offsets into the original capture string, suitable for attributed text.
public struct CaptureToken {
    public enum Kind { case date, time, duration, goal, due, priority }
    public let kind: Kind
    public let range: NSRange
}

/// Parsed capture. Unrecognized words and unknown goal tags stay in the title.
public struct ParsedCapture {
    public let title: String
    public let date: Date?
    public let durationMinutes: Int?
    public let goalID: UUID?
    public let dueDate: Date?
    public let priority: String?
    public let tokens: [CaptureToken]
}

/// Offline English capture parser using an injected clock and local calendar.
public enum QuickCaptureParser {
    /// Extracts scheduling chips while retaining unrecognized input in the capture title.
    /// A date without a year is the next one, so "Jan 5" typed in December is a week away. Search looks back too (`upcoming: false`).
    public static func parse(_ text: String, goals: [Goal] = [], now: Date, calendar: Calendar = AppCalendar.current,
                             upcoming: Bool = true) -> ParsedCapture {
        let source = text as NSString, all = NSRange(location:0,length:source.length)
        var tokens = [CaptureToken]()
        var goalTags = [NSTextCheckingResult]()
        func matches(_ pattern: String) -> [NSTextCheckingResult] {
            (try? NSRegularExpression(pattern:pattern,options:.caseInsensitive))?.matches(in:text,range:all).filter { hit in
                !tokens.contains { NSIntersectionRange($0.range,hit.range).length > 0 }
                    && !goalTags.contains { NSIntersectionRange($0.range,hit.range).length > 0 }
            } ?? []
        }
        func part(_ m: NSTextCheckingResult,_ i: Int) -> String {
            let range = m.range(at:i)
            return range.location == NSNotFound ? "" : source.substring(with:range).lowercased()
        }
        func token(_ kind: CaptureToken.Kind,_ m: NSTextCheckingResult) { tokens.append(.init(kind:kind,range:m.range)) }
        let today = calendar.startOfDay(for:now)
        var goalID: UUID?, due: Date?, date: Date?, priority: String?, duration: Int?
        goalTags = matches(#"#([\p{L}\p{N}_-]+)"#)
        if let m = goalTags.first {
            func slug(_ title: String) -> String { title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator:"-") }
            if let goal = goals.first(where:{ !$0.isDeleted && !$0.archived && slug($0.title) == slug(part(m,1)) }) {
                goalID = goal.id; token(.goal,m)
            }
        }
        if let m = matches(#"!(high|medium|normal|low)\b"#).first {
            priority = part(m,1); token(.priority,m)
        }

        // How long: "1h30", "1.5 hours", "2-3 hours" (the longer), "45 min". Never part of another number.
        // "In 2 hours call the bank" says when, not how long.
        let alone = #"(?<![\d.,:/£$€–-])(?<!^in\s)\b(?:for\s+|(?<!^)in\s+)?"#, upTo = #"(?:\d{1,3}(?:[.,]\d{1,2})?\s*(?:-|–|to)\s*)?"#
        func lasts(_ minutes: Double,_ m: NSTextCheckingResult) {
            guard duration == nil, minutes >= 1, minutes <= 1440 else { return }
            duration = Int(minutes.rounded()); token(.duration,m)
        }
        let hours = #"(\d{1,4}(?:[.,]\d{1,2})?)\s*(?:(?:hours?|hrs?|h)\s*(\d{1,2})\s*(?:minutes?|mins?|m)|h\s*(\d{2})(?!\s*(?:am|pm)\b|[:.]\d)|hours?|hrs?|h)\b"#
        if let m = matches(alone + upTo + hours).first {
            let whole = Double(part(m,1).replacingOccurrences(of:",",with:".")) ?? 0
            lasts(whole*60 + (Double(part(m,2) + part(m,3)) ?? 0),m)
        }
        if duration == nil, let m = matches(alone + upTo + #"(\d{1,5})\s*(minutes?|mins?|m)\b"#).first {
            // "Swim 400m" is a distance.
            let minutes = Double(part(m,1)) ?? 0
            if part(m,2) != "m" || minutes <= 240 { lasts(minutes,m) }
        }

        // Which day, and whether it is the day to do it or the day it is due.
        func found(_ day: Date,_ m: NSTextCheckingResult) {
            if part(m,1).isEmpty { if date == nil { date = day; token(.date,m) } }
            else if due == nil { due = day; token(.due,m) }
        }
        let lead = #"(?:\b(due|by)\s+(?:(?:on|by)\s+)?|\bon\s+)?"#
        for m in matches(lead + #"\b(\d{4})-(\d{2})-(\d{2})\b"#) {
            if let d = dated(year:Int(part(m,2)),month:Int(part(m,3)) ?? 0,day:Int(part(m,4)) ?? 0,today:today,upcoming:upcoming,calendar:calendar) { found(d,m) }
        }
        let months = ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"]
        let month = #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"#
        let number = #"(\d{1,2})(?:st|nd|rd|th)?"#, year = #"(?:,?\s+(\d{4}))?"#
        func named(_ m: NSTextCheckingResult,month: Int,day: Int) {
            guard let i = months.firstIndex(of:String(part(m,month).prefix(3))),
                  let d = dated(year:Int(part(m,4)),month:i+1,day:Int(part(m,day)) ?? 0,today:today,upcoming:upcoming,calendar:calendar) else { return }
            found(d,m)
        }
        for m in matches(lead + #"\b"# + month + #"\s+"# + number + #"(?![:.]\d|\s*(?:am|pm)\b)"# + year + #"\b"#) { named(m,month:2,day:3) }
        for m in matches(lead + #"(?:\bthe\s+)?(?<![\d.,:/£$€–-])\b"# + number + #"\s+(?:of\s+)?"# + month + #"(?!\s+(?:be|come|not|have|need|want|join|attend)\b)"# + year + #"\b"#) { named(m,month:3,day:2) }

        // Days by name, unless the word is doing another job: "I sat with Mum", "sun cream", "every Friday", "today's paper".
        let sat = #"(?<!\b(?:i|we|he|she|they|you|who)\s)sat(?:urday)?(?!\s+(?:with|down|next|by|through)\b)"#
        let sun = #"sun(?:day)?(?!\s*(?:cream|screen|block|hat|glasses|tan|lotion|lounger|shade)s?\b)"#
        let names = #"(?:next\s+)?(?:mon(?:day)?|tue(?:s(?:day)?)?|wed(?:nesday)?|thu(?:rs?(?:day)?)?|fri(?:day)?|"# + sat + "|" + sun + ")"
        let dayPattern = #"(?:\bthis\s+)?(?<!\b(?:the|every|each|last)\s)(?<![-–])\b(today|tomorrow|tonight|next\s+week|"# + names + #")\b(?!['’.-]\w)"#
        for m in matches(lead + dayPattern) { found(day(part(m,2),today:today,calendar:calendar),m) }

        // What time. Straight after a due day, or after "by", it is when the task is due.
        func at(_ minute: Int,_ m: NSTextCheckingResult) {
            let isDue = ["by","due"].contains(part(m,1)) || tokens.contains { t in
                guard t.kind == .due, t.range.upperBound <= m.range.location else { return false }
                let gap = NSRange(location:t.range.upperBound,length:m.range.location-t.range.upperBound)
                return source.substring(with:gap).allSatisfy { $0.isWhitespace || $0 == "," }
            }
            if isDue {
                due = clock(minute,day:due ?? date ?? today,calendar:calendar)
                if !tokens.contains(where:{ $0.kind == .due }) { date = nil }
            } else { date = clock(minute,day:date ?? today,calendar:calendar) }
            token(.time,m)
        }
        func twelve(_ m: NSTextCheckingResult,_ i: Int,_ half: String) -> Int {
            (Int(part(m,i)) ?? 0)%12*60 + (Int(part(m,i+1)) ?? 0) + (half == "pm" ? 720 : 0)
        }
        func plain(_ m: NSTextCheckingResult,_ i: Int) -> Int { (Int(part(m,i)) ?? 0)*60 + (Int(part(m,i+1)) ?? 0) }
        func between(_ start: Int,_ end: Int,_ m: NSTextCheckingResult) {
            at(start,m)
            if duration == nil, start != end { duration = (end-start+1440)%1440 }
        }
        // "Tonight at 10" and "8:30 tonight" are in the evening. "5:30" typed after half past five in the morning is this afternoon.
        let tonight = tokens.contains { source.substring(with:$0.range).lowercased().hasSuffix("tonight") }
        func evening(_ m: NSTextCheckingResult,_ start: Int) -> Int {
            guard (60..<720).contains(start), !part(m,2).hasPrefix("0") else { return 0 }
            if tonight { return 720 }
            let clockNow = calendar.component(.hour,from:now)*60 + calendar.component(.minute,from:now)
            return upcoming && date == nil && due == nil && start < 480 && start < clockNow && start+720 > clockNow ? 720 : 0
        }
        let free = #"(?<![\d.,:/£$€–-])"#, before = #"(?:\b(by|due|at|from)\s+)?"#, until = #"\s*(?:-|–|to|until|till)\s*"#
        let h12 = #"(1[0-2]|0?[1-9])(?:[:.]([0-5]\d))?"#, h24 = #"([01]?\d|2[0-3]):([0-5]\d)"#
        if let m = matches(free + before + #"\b"# + h12 + #"\s*(am|pm)?"# + until + h12 + #"\s*(am|pm)\b"#).first {
            let end = twelve(m,5,part(m,7))
            var start = twelve(m,2,part(m,4).isEmpty ? part(m,7) : part(m,4))
            // "11-1pm" starts in the morning.
            if part(m,4).isEmpty, start >= end { start = (start+720)%1440 }
            between(start,end,m)
        } else if let m = matches(free + before + #"\b"# + h24 + until + h24 + #"\b"#).first {
            let start = plain(m,2), later = evening(m,start)
            between(start+later,plain(m,4)+(plain(m,4) > start ? later : 0),m)
        } else if let m = matches(free + before + #"\b"# + h12 + #"\s*(am|pm)\b"#).first {
            at(twelve(m,2,part(m,4)),m)
        } else if let m = matches(free + before + #"\b"# + h24 + #"\b"#).first {
            at(plain(m,2)+evening(m,plain(m,2)),m)
        } else if tonight, let m = matches(free + #"(?:(?<=tonight\s)\b(at)\s+(1[01]|[5-9])\b(?!\s*(?:[-–:.%]\d|to\b|h|min|m\b))|\b(at)\s+(1[01]|[5-9])(?=\s*(?:$|,|tonight\b)))"#).first {
            at((Int(part(m,2) + part(m,4)) ?? 0)*60+720,m)
        }

        tokens.sort { $0.range.location < $1.range.location }
        let remaining = NSMutableString(string:text)
        for token in tokens.reversed() { remaining.replaceCharacters(in:token.range,with:" ") }
        var title = (remaining as String).split(whereSeparator:\.isWhitespace).joined(separator:" ")
        if !tokens.isEmpty { title = title.replacingOccurrences(of:#"\s*(\(\s*\)|\[\s*\])"#,with:"",options:.regularExpression) }
        // "Friday: dentist" and "Dentist, Friday" leave no stray mark behind.
        if !tokens.isEmpty { title = title.trimmingCharacters(in:CharacterSet(charactersIn:" ,;:-–")) }
        return .init(title:title,date:date,durationMinutes:duration,goalID:goalID,dueDate:due,priority:priority,tokens:tokens)
    }

    private static func day(_ phrase: String,today: Date,calendar: Calendar) -> Date {
        var offset = 0
        if phrase == "tomorrow" { offset = 1 }
        else if phrase == "tonight" { return clock(20*60,day:today,calendar:calendar) }
        else if phrase != "today", let word = phrase.split(whereSeparator:\.isWhitespace).last {
            if word == "week" { offset = 7 }
            else if let index = ["sun","mon","tue","wed","thu","fri","sat"].firstIndex(of:String(word.prefix(3))) {
                offset = (index+1-calendar.component(.weekday,from:today)+7)%7
                if offset == 0 && phrase.hasPrefix("next") { offset = 7 }
            }
        }
        return calendar.date(byAdding:.day,value:offset,to:today)!
    }

    /// A real calendar day. Without a year it is this year's, or the next year that has one once it is over a month gone.
    private static func dated(year: Int?,month: Int,day: Int,today: Date,upcoming: Bool,calendar: Calendar) -> Date? {
        var days = Calendar(identifier:.gregorian)
        days.timeZone = calendar.timeZone
        let this = days.component(.year,from:today), earliest = days.date(byAdding:.day,value:-30,to:today)!
        for y in year.map({ [$0] }) ?? Array(this...(this+8)) {
            let parts = DateComponents(year:y,month:month,day:day)
            guard parts.isValidDate(in:days), let d = days.date(from:parts) else { continue }
            if year != nil || !upcoming || d >= earliest { return days.startOfDay(for:d) }
        }
        return nil
    }
}
