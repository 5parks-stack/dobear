import Foundation

/// Changes waiting for review add up. A new plan never pushes out one that is still waiting: it joins it, and only
/// speaks for the items both of them change.
extension ChangeSet {
    /// `blocks` as they will be once this set is kept.
    public func applied(to blocks: [Block]) -> [Block] {
        let ids = Set(ops.flatMap { [$0.before?.id, $0.after?.id] }.compactMap { $0 })
        return blocks.filter { !ids.contains($0.id) } + ops.compactMap(\.after) + (edits ?? []).compactMap(\.block)
    }

    /// This set without its proposal for the same piece of work as `edit`, which `edit` would replace.
    public func without(sameWorkAs edit: EditOp) -> ChangeSet {
        var copy = self
        copy.edits = edits?.filter { !$0.isSameWork(as: edit) }
        return copy
    }

    /// This set with every use of an item's id changed to another.
    private func pointing(_ ids: [(UUID, UUID)]) -> ChangeSet {
        guard let data = try? JSONEncoder().encode(self), var text = String(data: data, encoding: .utf8) else { return self }
        for (old, new) in ids { text = text.replacingOccurrences(of: old.uuidString, with: new.uuidString) }
        return (try? JSONDecoder().decode(ChangeSet.self, from: Data(text.utf8))) ?? self
    }

    /// True for `id` itself and for every earlier plan that joined this one.
    public func covers(_ id: UUID) -> Bool { self.id == id || (includes ?? []).contains(id) }

    /// This waiting set plus `new`. For the same block or task the newer change wins. `whole` marks a full plan (a week or a
    /// day), which also replaces the goal time an earlier plan suggested. `clashes` are waiting changes, still in the
    /// result, whose time the new plan wants too.
    public func adding(_ new: ChangeSet, whole: Bool = false) -> (set: ChangeSet, clashes: [ChangeOp]) {
        // The same new milestone or area proposed again: what already points at it follows the newer one.
        let again = (edits ?? []).flatMap { old in
            (new.edits ?? []).filter { $0.kind == old.kind && old.addsSame(as: $0) }.compactMap { newer -> (UUID, UUID)? in
                guard let a = old.newItem, let b = newer.newItem, a != b else { return nil }
                return (a, b)
            }
        }
        guard again.isEmpty else { return pointing(again).adding(new, whole: whole) }
        let blockIds = Set(new.ops.flatMap { [$0.before?.id, $0.after?.id] }.compactMap { $0 })
        let booked = Set(new.ops.filter { $0.kind == .add }.compactMap { $0.after?.taskId })
        let goals = Set(new.ops.filter { $0.kind == .add && $0.after?.taskId == nil }.compactMap { $0.after?.goalId })
        let touched = Set(new.ops.flatMap { [$0.before?.taskId, $0.after?.taskId] }.compactMap { $0 } + (new.edits ?? []).compactMap(\.taskId))
        let gone = Set((new.edits ?? []).filter { $0.kind == .drop || $0.kind == .complete }.compactMap(\.taskId))

        func overlaps(_ a: Block, _ b: Block) -> Bool { a.start < b.end && b.start < a.end }
        func outdated(_ op: ChangeOp) -> Bool {
            if [op.before?.id, op.after?.id].contains(where: { $0.map(blockIds.contains) ?? false }) { return true }
            if [op.before?.taskId, op.after?.taskId].contains(where: { $0.map(gone.contains) ?? false }) { return true }
            guard op.kind == .add, let block = op.after else { return false }
            if let task = block.taskId { return booked.contains(task) }
            if whole, let goal = block.goalId, goals.contains(goal) { return true }
            // The same thing offered twice for the same time.
            return new.ops.contains { $0.kind == .add && $0.after.map { $0.title == block.title && $0.goalId == block.goalId && overlaps($0, block) } ?? false }
        }
        let replaced = Set((edits ?? []).filter { old in (new.edits ?? []).contains { old.addsSame(as: $0) } }.compactMap(\.newItem))
        func outdated(_ edit: EditOp) -> Bool {
            if (new.edits ?? []).contains(where: { edit.addsSame(as: $0) }) || edit.needs.map(replaced.contains) ?? false { return true }
            if let task = edit.taskId {
                if gone.contains(task) { return true }
                // A newer change to a task takes back an earlier "delete" or "done" for it.
                if edit.kind == .drop || edit.kind == .complete, touched.contains(task) { return true }
            }
            guard edit.kind != .create else { return (new.edits ?? []).contains { edit.isSameWork(as: $0) } }
            return (new.edits ?? []).contains {
                $0.kind == edit.kind && $0.seasonId == edit.seasonId && $0.taskId == edit.taskId && $0.milestoneId == edit.milestoneId && $0.goalId == edit.goalId
                    && (edit.kind != .restDay || $0.date == edit.date)
                    && (edit.kind != .rule || edit.rule?.id == $0.rule?.id || $0.rule.map { edit.rule?.isReplaced(by: $0) ?? false } ?? false)
            }
        }
        // Both halves of a split go together.
        let splits = Set(ops.filter(outdated).compactMap(\.linkedSplit))
        let keptOps = ops.filter { !outdated($0) && !($0.linkedSplit.map(splits.contains) ?? false) }
        var keptEdits = (edits ?? []).filter { !outdated($0) }
        guard !keptOps.isEmpty || !keptEdits.isEmpty || restDay != nil else {
            var only = new
            only.includes = Array(Set((includes ?? []) + [id] + (new.includes ?? [])))
            return (only, [])
        }

        var out = new
        out.ops = keptOps + new.ops
        if let day = restDay, new.restDay != day {
            if new.restDay == nil {
                out.restDay = day
                out.skipRestHabits = skipRestHabits
            } else {
                var rest = EditOp(kind: .restDay, subject: "Rest day", before: "Work day", after: TimeFormat.day(day), reason: "")
                rest.date = day
                keptEdits.append(rest)
            }
        }
        // New areas, then new milestones, before the changes that use them.
        let every = keptEdits + (new.edits ?? [])
        let allEdits = every.filter { $0.kind == .addArea } + every.filter { $0.kind == .addMilestone } + every.filter { $0.newItem == nil }
        out.edits = allEdits.isEmpty ? nil : allEdits
        out.includes = Array(Set((includes ?? []) + [id] + (new.includes ?? [])))
        // The strictest check of the two applies to both.
        out.source = [source, new.source].contains(.ai) ? .ai : [source, new.source].contains(.rule) ? .rule : .user
        if title != new.title { out.title = "Combined plan" }
        if summary != new.summary { out.summary = "" }
        let placed = Set(out.ops.compactMap { $0.after?.taskId })
        let parked = Array(Set((notPlaced ?? []) + (new.notPlaced ?? [])).subtracting(placed)).sorted { $0.uuidString < $1.uuidString }
        out.notPlaced = parked.isEmpty ? nil : parked
        let questions = (splitQuestions ?? []) + (new.splitQuestions ?? []).filter { !(splitQuestions ?? []).contains($0) }
        out.splitQuestions = questions.isEmpty ? nil : questions
        let choices = (alternatives ?? []).filter { old in !(new.alternatives ?? []).contains { $0.chosen == old.chosen } } + (new.alternatives ?? [])
        out.alternatives = choices.isEmpty ? nil : choices

        let taken = (new.ops.compactMap(\.after) + (new.edits ?? []).compactMap(\.block)).filter { !$0.kind.isReservation }
        let clashes = keptOps.filter { op in
            guard let block = op.after, !block.kind.isReservation else { return false }
            return taken.contains { overlaps($0, block) }
        }
        return (out, clashes)
    }
}

extension ChangeOp {
    /// A change to the pin alone: true pins the booking, false unpins it. nil for every other change.
    public var pinsOnly: Bool? {
        guard kind == .edit, let before, let after, before.start == after.start, before.end == after.end,
              before.isPinned != after.isPinned else { return nil }
        return after.isPinned
    }
}

extension EditOp {
    /// The id of the milestone or support area this adds.
    var newItem: UUID? { kind == .addMilestone ? milestoneId : kind == .addArea ? goalId : nil }
}
