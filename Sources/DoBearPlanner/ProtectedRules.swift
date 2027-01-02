import Foundation
import DoBearCore

/// Keeps the blocks of repeating protected windows (`ProtectedRule`) in place. Run it on launch, when the day
/// changes and after a rule is edited; it only touches what needs to change.
public extension ProtectedWindows {
    /// How far ahead occurrences exist as blocks. It rolls forward every day, so protection never runs out.
    static let horizonWeeks = 8

    /// The rule's window on `day`, at its clock times on that date (so 09:00 stays 09:00 across a clock change).
    static func occurrence(_ rule: ProtectedRule, on day: Date, calendar cal: Calendar) -> DateInterval? {
        let d = cal.startOfDay(for: day)
        guard let start = cal.date(bySettingHour: rule.startMinute / 60, minute: rule.startMinute % 60, second: 0, of: d),
              let endDay = rule.endMinute > rule.startMinute ? d : cal.date(byAdding: .day, value: 1, to: d),
              let end = cal.date(bySettingHour: rule.endMinute / 60, minute: rule.endMinute % 60, second: 0, of: endDay),
              end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// A block for one occurrence, carrying the rule's scope and options.
    static func block(for rule: ProtectedRule, day: Date, window: DateInterval, data d: AppData, now: Date) -> Block {
        var b = Block(title: "Protected", kind: .protected, start: window.start, end: window.end, now: now)
        apply(rule, to: &b, data: d)
        b.seriesId = rule.id
        b.seriesDay = day
        return b
    }

    private static func apply(_ rule: ProtectedRule, to b: inout Block, data d: AppData) {
        b.protectedGoalId = rule.protectedGoalId
        b.protectedMilestoneId = rule.protectedMilestoneId
        b.protectedTaskId = rule.protectedTaskId
        b.goalId = rule.protectedGoalId
            ?? rule.protectedMilestoneId.flatMap { m in d.milestones.first { $0.id == m }?.goalId }
            ?? rule.protectedTaskId.flatMap { t in d.tasks.first { $0.id == t }?.goalId }
        b.releasesUnusedTime = rule.releasesUnusedTime
        b.blockingPresetID = rule.blockingPresetID
        b.title = label(b, goals: d.goals, milestones: d.milestones, tasks: d.tasks)
    }

    /// Brings protected blocks in line with the rules: adds missing occurrences up to `horizonWeeks` ahead, rewrites
    /// upcoming ones after "edit all", removes upcoming ones a rule no longer covers, and turns old fixed weekly sets
    /// into rules. Past and in-progress blocks, blocks moved by hand, and "This one" edits are never touched.
    /// Returns true when anything changed.
    @discardableResult
    static func sync(_ d: inout AppData, now: Date, calendar cal: Calendar) -> Bool {
        var changed = adoptLegacySeries(&d, now: now, calendar: cal)
        let rules = d.protectedRules ?? []
        guard !rules.isEmpty else { return changed }
        let today = cal.startOfDay(for: now)
        let horizonEnd = cal.date(byAdding: .day, value: horizonWeeks * 7, to: today)!
        func day(of b: Block) -> Date { cal.startOfDay(for: b.seriesDay ?? b.start) }

        var byRule: [UUID: [Int]] = [:]
        for i in d.blocks.indices where d.blocks[i].kind == .protected {
            if let s = d.blocks[i].seriesId { byRule[s, default: []].append(i) }
        }
        for rule in rules {
            let indices = byRule[rule.id] ?? []
            let skipped = rule.skippedDays ?? []
            // Upcoming = not started yet; only these follow rule edits.
            for i in indices where !d.blocks[i].isDeleted && d.blocks[i].start > now && d.blocks[i].completedAt == nil {
                let occDay = day(of: d.blocks[i])
                let covered = !rule.isDeleted && rule.weekdays.contains(cal.component(.weekday, from: occDay))
                    && occDay >= cal.startOfDay(for: rule.startDay) && !skipped.contains(occDay)
                if !covered {
                    d.blocks[i].deletedAt = now; d.blocks[i].updatedAt = now; changed = true
                } else if rule.updatedAt > d.blocks[i].updatedAt || d.blocks[i].seriesDay.map({ $0 != occDay }) == true,
                          let w = occurrence(rule, on: occDay, calendar: cal), w.start >= now {
                    // The rule was edited after this block was last touched: follow it ("edit all").
                    var b = d.blocks[i]
                    b.seriesDay = occDay; b.start = w.start; b.end = w.end
                    apply(rule, to: &b, data: d)
                    b.updatedAt = now
                    if b != d.blocks[i] { d.blocks[i] = b; changed = true }
                }
            }
            guard !rule.isDeleted else { continue }
            // Any block for a day (even one the user deleted) means that occurrence is handled.
            let present = Set(indices.map { day(of: d.blocks[$0]) })
            var dayCursor = max(today, cal.startOfDay(for: rule.startDay))
            while dayCursor < horizonEnd {
                if rule.weekdays.contains(cal.component(.weekday, from: dayCursor)), !present.contains(dayCursor),
                   !skipped.contains(dayCursor), let w = occurrence(rule, on: dayCursor, calendar: cal), w.end > now {
                    d.blocks.append(block(for: rule, day: dayCursor, window: w, data: d, now: now))
                    changed = true
                }
                dayCursor = cal.date(byAdding: .day, value: 1, to: dayCursor)!
            }
        }
        return changed
    }

    /// Weekly sets made before rules existed (blocks sharing a `seriesId`, 8 weeks long) become rules, so they keep
    /// going instead of stopping when the last copy passes.
    private static func adoptLegacySeries(_ d: inout AppData, now: Date, calendar cal: Calendar) -> Bool {
        let known = Set((d.protectedRules ?? []).map(\.id))
        let groups = Dictionary(grouping: d.blocks.filter { $0.kind == .protected && !$0.isDeleted && $0.seriesId != nil && !known.contains($0.seriesId!) },
                                by: { $0.seriesId! })
        var rules = d.protectedRules ?? []
        for (id, blocks) in groups where blocks.count >= 2 {
            guard let latest = blocks.max(by: { $0.start < $1.start }), let first = blocks.min(by: { $0.start < $1.start }) else { continue }
            let startMinute = cal.component(.hour, from: latest.start) * 60 + cal.component(.minute, from: latest.start)
            let endMinute = cal.component(.hour, from: latest.end) * 60 + cal.component(.minute, from: latest.end)
            var rule = ProtectedRule(id: id, weekdays: Set(blocks.map { cal.component(.weekday, from: $0.start) }),
                                     startMinute: startMinute, endMinute: endMinute, startDay: cal.startOfDay(for: first.start), now: now)
            rule.protectedGoalId = latest.protectedGoalId
            rule.protectedMilestoneId = latest.protectedMilestoneId
            rule.protectedTaskId = latest.protectedTaskId
            rule.releasesUnusedTime = latest.releasesUnusedTime
            rule.blockingPresetID = latest.blockingPresetID
            // Created "before" its blocks so adoption never rewrites them.
            rule.updatedAt = .distantPast
            rules.append(rule)
        }
        guard rules.count != (d.protectedRules ?? []).count else { return false }
        d.protectedRules = rules
        return true
    }

    /// The live rule behind a block, if it belongs to one.
    static func rule(for block: Block, in d: AppData) -> ProtectedRule? {
        guard block.kind == .protected, let id = block.seriesId else { return nil }
        return d.protectedRules?.first { $0.id == id && !$0.isDeleted }
    }

    /// "This one": the occurrence becomes a standalone block and the rule skips its day from now on.
    static func detach(_ blockId: UUID, in d: inout AppData, now: Date, calendar cal: Calendar) {
        guard let i = d.blocks.firstIndex(where: { $0.id == blockId }), let id = d.blocks[i].seriesId,
              let r = d.protectedRules?.firstIndex(where: { $0.id == id }) else { return }
        let day = d.blocks[i].seriesDay ?? cal.startOfDay(for: d.blocks[i].start)
        d.protectedRules![r].skippedDays = (d.protectedRules![r].skippedDays ?? []).union([day])
        d.protectedRules![r].updatedAt = max(d.protectedRules![r].updatedAt, d.protectedRules![r].createdAt)
        d.blocks[i].seriesId = nil
        d.blocks[i].seriesDay = nil
        d.blocks[i].updatedAt = now
    }
}
