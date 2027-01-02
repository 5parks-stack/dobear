import Foundation

// MARK: - Edit ops (additive): non-block edits reviewed in the same ChangeSet as block ops

/// What an `EditOp` changes. Block moves stay `ChangeOp`s; these edit tasks, milestones and settings.
public enum EditOpKind: String, Codable, Sendable, CaseIterable {
    case rename, estimate, due, energy, list, link, waiting, split, reopen, topThing,
        milestoneDue, milestoneWeight, restDay,
        /// Drop a task (tombstone) and its unfinished future blocks (goal recovery "Trim").
        drop,
        /// Move a goal's flexible end date (goal recovery "Move a flexible date").
        goalEnd,
        /// A new task (`parts[0]`), with its first block (`block`) when the owner named a time.
        create,
        /// Tick a task off.
        complete,
        /// Partly done: `weight` is the percent finished.
        progress, seasonDates,
        /// Remember a lasting rule (`rule`), or forget one (`rule`, `forget`).
        rule,
        /// A new milestone (`milestone`) under a goal, or a new support area (`area`).
        addMilestone, addArea, milestoneRename

    public var label: String {
        switch self {
        case .rename: "Rename"
        case .estimate: "Estimate"
        case .due: "Due"
        case .energy: "Energy"
        case .list: "List"
        case .link: "Link"
        case .waiting: "Waiting"
        case .split: "Split"
        case .reopen: "Reopen"
        case .topThing: "Top Thing"
        case .milestoneDue: "Milestone due"
        case .milestoneWeight: "Weight"
        case .restDay: "Rest day"
        case .drop: "Drop"
        case .goalEnd: "Goal end"
        case .create: "New task"
        case .complete: "Done"
        case .seasonDates: "Season dates"
        case .progress: "Progress"
        case .rule: "Rule"
        case .addMilestone: "New milestone"
        case .addArea: "New support area"
        case .milestoneRename: "Rename"
        }
    }
}

/// One proposed edit. Carries the new values plus display text (`subject`, `before` → `after`) and a reason.
/// Applied by `DataStore.apply` in the same undo step as the set's block ops.
public struct EditOp: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: EditOpKind
    public var seasonId: UUID?
    public var seasonStart: Date?
    public var seasonEnd: Date?
    public var originalStart: Date?
    public var originalEnd: Date?
    public var moveWork: Bool?
    public var sharedGoals: Set<UUID>?
    public var sharedTasks: Set<UUID>?
    public var taskId: UUID?
    public var milestoneId: UUID?
    public var goalId: UUID?
    public var listId: UUID?
    public var title: String?
    public var minutes: Int?
    /// Due date, waiting-until, milestone due, Top Thing day or rest day (start of day), by kind.
    public var date: Date?
    public var energy: EnergyTag?
    /// Waiting reason.
    public var text: String?
    public var weight: Double?
    /// Split into tasks: the new tasks (the original is removed).
    public var parts: [TaskItem]?
    /// Split into subtasks: appended to the task.
    public var subtasks: [Subtask]?
    /// Create: the new task's first block, reviewed with it as one change (additive, optional).
    public var block: Block?
    /// Create: one part of a bigger piece of work. Parts with the same `group` were proposed together under `groupTitle`,
    /// and `taskId` is the task they take the place of, if there was one (additive, optional).
    public var group: UUID?
    public var groupTitle: String?
    /// The parts before this one, in order. The nearest one the owner keeps becomes its "Do after".
    public var follows: [UUID]?
    /// Rule: what to remember, or to forget when `forget` is true (additive, optional).
    public var rule: PlanRule?
    public var forget: Bool?
    /// The owner asked for this value, so it starts ticked in the review (additive, optional).
    public var requested: Bool?
    /// Add milestone or support area: the new item. `milestoneId` or `goalId` carries its id too (additive, optional).
    public var milestone: Milestone?
    public var area: Goal?
    /// The title of a proposed new task this takes the place of.
    public var replaces: String?
    /// The new milestone this change makes room for. Without that milestone the change is skipped.
    public var needs: UUID?
    public var subject: String
    public var before: String
    public var after: String
    public var reason: String

    public init(id: UUID = UUID(), kind: EditOpKind, subject: String, before: String, after: String, reason: String) {
        self.id = id; self.kind = kind; self.subject = subject; self.before = before; self.after = after; self.reason = reason
    }

    /// False when the target vanished. Checked again at apply time. (Protected time is a block `ChangeOp`.)
    public func stillValid(in d: AppData) -> Bool {
        if kind == .seasonDates {
            guard let seasonId, let seasonStart, let seasonEnd,
                  let old = d.seasons.first(where: { $0.id == seasonId && !$0.isDeleted }),
                  old.start == originalStart, old.end == originalEnd else { return false }
            return Season.available(start: seasonStart, end: seasonEnd, except: seasonId, in: d.seasons)
        }
        if kind == .rule {
            guard let rule else { return false }
            let saved = d.settings.planner.savedRules ?? []
            if forget == true { return saved.contains { $0.id == rule.id } }
            if let id = rule.taskId, !d.tasks.contains(where: { $0.id == id && !$0.isDeleted }) { return false }
            if let id = rule.goalId, !d.goals.contains(where: { $0.id == id && !$0.isDeleted }) { return false }
            return PlanRule.saving(rule, to: saved).count <= PlanRule.limit
        }
        if let t = taskId {
            guard let task = d.tasks.first(where: { $0.id == t }) else { return false }
            if kind == .create {
                // The first part kept takes the task's place; the others follow that part.
                return precedingPart(in: d) != nil || (!task.isDeleted && !task.isDone)
            }
            guard !task.isDeleted else { return false }
        }
        func live(goal id: UUID?) -> Bool { d.goals.contains { $0.id == id && !$0.isDeleted } }
        func live(mark id: UUID?) -> Bool { d.milestones.contains { $0.id == id && !$0.isDeleted } }
        if let needs, !live(mark: needs) { return false }
        switch kind {
        case .goalEnd:
            return d.goals.contains { goal in
                goal.id == goalId && !goal.isDeleted && goal.goalKind != .outcome
                    && (originalEnd == nil || goal.endDate == originalEnd)
            }
        case .milestoneDue where originalEnd != nil:
            // Recovery can only move the flexible date originally shown for review.
            return d.milestones.contains { mark in
                mark.id == milestoneId && !mark.isDeleted && !mark.isDone && !mark.isPinned && mark.dueDate == originalEnd
            }
        case .milestoneDue, .milestoneWeight, .milestoneRename: return milestoneId == nil || live(mark: milestoneId)
        case .addMilestone: return milestone != nil && live(goal: goalId) && !live(mark: milestoneId)
        case .addArea: return area != nil && !live(goal: goalId)
        case .list: return listId == nil || (d.taskLists ?? []).contains { $0.id == listId && !$0.isDeleted }
        case .link: return (goalId == nil || live(goal: goalId)) && (milestoneId == nil || live(mark: milestoneId))
        default: return true
        }
    }

    /// True when this change only makes sense together with `other`: a milestone in a new area, a link to a new milestone.
    public func builds(on other: EditOp) -> Bool {
        guard id != other.id else { return false }
        switch other.kind {
        case .addArea: return other.goalId != nil && (goalId == other.goalId || parts?.first?.goalId == other.goalId)
        case .addMilestone:
            guard let new = other.milestoneId else { return false }
            return needs == new || milestoneId == new || parts?.first?.milestoneId == new
        default: return false
        }
    }

    /// The title of the task, milestone or support area this adds.
    public var newTitle: String? {
        switch kind {
        case .create: group == nil ? parts?.first?.title : nil
        case .addMilestone: milestone?.title
        case .addArea: area?.title
        default: nil
        }
    }

    /// Two proposals to add the same thing, perhaps as something else ("a milestone rather than a task").
    public func addsSame(as newer: EditOp) -> Bool {
        guard let mine = newTitle, let theirs = newer.newTitle else { return false }
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return same(mine, theirs) || newer.replaces.map { same(mine, $0) } ?? false
    }

    /// The nearest earlier part of the same work that is on the list.
    private func precedingPart(in d: AppData) -> UUID? {
        follows?.last { id in d.tasks.contains { $0.id == id && !$0.isDeleted } }
    }

    /// Two proposals for the same piece of work: the newer one replaces the older.
    public func isSameWork(as other: EditOp) -> Bool {
        guard let group, let theirs = other.group, group != theirs else { return false }
        if let taskId, taskId == other.taskId { return true }
        guard let a = groupTitle, let b = other.groupTitle else { return false }
        return a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// Applies the edit to `d`. Returns blocks that need calendar mirroring.
    public func apply(to d: inout AppData, now: Date = Date(), calendar: Calendar = AppCalendar.current) -> [Block] {
        guard stillValid(in: d) else { return [] }
        var touched: [Block] = []
        func task(_ body: (inout TaskItem) -> Void) {
            guard let id = taskId, let i = d.tasks.firstIndex(where: { $0.id == id }) else { return }
            body(&d.tasks[i])
            d.tasks[i].updatedAt = now
        }
        /// Takes a task off the list with its unfinished blocks from now on.
        func retire(_ id: UUID) {
            if let i = d.tasks.firstIndex(where: { $0.id == id }) { d.tasks[i].deletedAt = now; d.tasks[i].updatedAt = now }
            for i in d.blocks.indices where d.blocks[i].taskId == id && !d.blocks[i].isDeleted
                && d.blocks[i].completedAt == nil && d.blocks[i].start >= now {
                d.blocks[i].deletedAt = now; d.blocks[i].updatedAt = now
                touched.append(d.blocks[i])
            }
        }
        switch kind {
        case .seasonDates:
            if let i = d.seasons.firstIndex(where: { $0.id == seasonId }), let seasonStart, let seasonEnd {
                d.seasons[i].start = seasonStart
                d.seasons[i].end = seasonEnd
                if let title { d.seasons[i].title = title }
                d.seasons[i].updatedAt = now
            }
        case .rename: task { if let title { $0.title = title } }
        case .estimate: task { if let minutes { $0.estimateMinutes = minutes } }
        case .due: task { $0.dueDate = date }
        case .energy: task { $0.energy = energy }
        case .list: task { $0.listId = listId }
        case .link: task { $0.goalId = goalId; $0.milestoneId = milestoneId }
        case .waiting:
            task { $0 = text == nil ? TaskRules.unblock($0) : { var t = $0; t.status = .waiting; t.waitingOn = text; t.waitingUntil = date; return t }($0) }
        case .reopen, .complete:
            guard let id = taskId else { break }
            let result = TaskRules.setDone(id, done: kind == .complete, tasks: d.tasks, blocks: d.blocks, now: now)
            for t in result.tasks {
                if let i = d.tasks.firstIndex(where: { $0.id == t.id }) { d.tasks[i] = t; d.tasks[i].updatedAt = now }
            }
            for b in result.blocks {
                if let i = d.blocks.firstIndex(where: { $0.id == b.id }) { d.blocks[i] = b; touched.append(b) }
            }
        case .progress:
            task { if let weight { $0 = TaskRules.setProgress($0, weight / 100) } }
        case .create:
            guard var new = parts?.first, !d.tasks.contains(where: { $0.id == new.id }) else { break }
            var block = block
            if let id = new.listId, !(d.taskLists ?? []).contains(where: { $0.id == id && !$0.isDeleted }) { new.listId = nil }
            // Its new milestone or area wasn't kept: the task still joins the list.
            if let id = new.milestoneId, !d.milestones.contains(where: { $0.id == id && !$0.isDeleted }) { new.milestoneId = nil }
            if let id = new.goalId, !d.goals.contains(where: { $0.id == id && !$0.isDeleted }) {
                new.goalId = nil
                block?.goalId = nil
            }
            if group != nil {
                let previous = precedingPart(in: d)
                if let previous { new.dependsOn = [previous] }
                if let taskId {
                    // What waited for the task now waits for the last part.
                    for i in d.tasks.indices {
                        guard let j = d.tasks[i].dependsOn?.firstIndex(of: previous ?? taskId) else { continue }
                        d.tasks[i].dependsOn?[j] = new.id
                        d.tasks[i].updatedAt = now
                    }
                    if previous == nil, let old = d.tasks.first(where: { $0.id == taskId }) {
                        new.dependsOn = old.dependsOn
                        new.conditionNote = old.conditionNote
                        new.notes = [new.notes, old.notes].filter { !$0.isEmpty }.joined(separator: "\n\n")
                        retire(taskId)
                    }
                }
            }
            d.tasks.append(new)
            if let block { d.blocks.append(block); touched.append(block) }
        case .split:
            guard let id = taskId, let original = d.tasks.first(where: { $0.id == id }),
                  SplitPolicy.canSplitTask(original, blocks: d.blocks, milestones: d.milestones, now: now)
            else { break }
            if let subtasks { task { $0.subtasks += subtasks } }
            if var parts, let id = taskId {
                // The original may have moved up to its parent list while this split was waiting.
                for i in parts.indices where parts[i].listId != nil {
                    if !(d.taskLists ?? []).contains(where: { $0.id == parts[i].listId && !$0.isDeleted }) {
                        parts[i].listId = original.listId
                    }
                }
                d.tasks += parts
                retire(id)
            }
        case .topThing:
            guard let id = taskId, let day = date.map({ calendar.startOfDay(for: $0) }) else { break }
            for i in d.tasks.indices {
                if d.tasks[i].id == id {
                    d.tasks[i].topThingDay = day; d.tasks[i].updatedAt = now
                } else if let top = d.tasks[i].topThingDay, calendar.isDate(top, inSameDayAs: day) {
                    d.tasks[i].topThingDay = nil; d.tasks[i].updatedAt = now
                }
            }
        case .milestoneDue, .milestoneWeight:
            if let id = milestoneId, let i = d.milestones.firstIndex(where: { $0.id == id }) {
                if kind == .milestoneDue { d.milestones[i].dueDate = date } else { d.milestones[i].weight = weight }
                d.milestones[i].updatedAt = now
            }
        case .milestoneRename:
            if let title, let i = d.milestones.firstIndex(where: { $0.id == milestoneId }) {
                d.milestones[i].title = title
                d.milestones[i].updatedAt = now
            }
        case .addMilestone:
            if var new = milestone {
                new.order = (d.milestones.filter { $0.goalId == new.goalId && !$0.isDeleted }.map(\.order).max() ?? -1) + 1
                d.milestones.append(new)
            }
        case .addArea:
            if let area { d.goals.append(area) }
        case .drop:
            guard let id = taskId else { break }
            retire(id)
        case .goalEnd:
            if let id = goalId, let i = d.goals.firstIndex(where: { $0.id == id }) {
                d.goals[i].endDate = date; d.goals[i].updatedAt = now
            }
        case .rule:
            guard let rule else { break }
            var saved = d.settings.planner.savedRules ?? []
            if forget == true { saved.removeAll { $0.id == rule.id } }
            else { saved = PlanRule.saving(rule, to: saved) }
            d.settings.planner.savedRules = saved.isEmpty ? nil : saved
        case .restDay:
            if let day = date.map({ calendar.startOfDay(for: $0) }) {
                d.settings.planner.restDays = (d.settings.planner.restDays ?? []).union([day])
            }
        }
        return touched
    }
}

extension Season {
    public static func available(start: Date, end: Date, except id: UUID?, in seasons: [Season]) -> Bool {
        end > start && !seasons.contains { !$0.isDeleted && $0.id != id && $0.start < end && start < $0.end }
    }

    public func edit(start: Date, end: Date, name: String? = nil, moveWork: Bool) -> EditOp {
        let shift = moveWork && start != self.start
        func range(_ a: Date, _ b: Date) -> String {
            TimeFormat.day(a) + " to " + TimeFormat.day(b.addingTimeInterval(-1))
        }
        var op = EditOp(kind: .seasonDates, subject: title, before: range(self.start, self.end),
                        after: range(start, end), reason: shift
                            ? "Move future bookings and flexible due dates. Exams and fixed dates stay."
                            : "Keep bookings and due dates.")
        op.seasonId = id
        op.originalStart = self.start
        op.originalEnd = self.end
        op.seasonStart = start
        op.seasonEnd = end
        op.title = name
        op.moveWork = shift
        return op
    }
}
