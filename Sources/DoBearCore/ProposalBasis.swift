import Foundation

/// What was already true of a proposed block when it went up for review. At Keep only what has turned true since
/// makes it stale, so nothing the planner itself allowed is refused.
public struct ProposalBasis: Sendable {
    var dueDate: Date?, minutes: Int?, originalTitle: String?
    var waiting = false, restDay = false, outsideHours = false, early: UUID?
    /// A later step, booked to start before this block ends.
    var overtaken: UUID?
    /// The task's open blocks, and the steps it depends on that had one.
    var booked: Set<UUID> = [], bookedSteps: Set<UUID> = []

    /// `blocks` are the live blocks as they will be once the set is kept.
    public init(_ block: Block, data: AppData, blocks: [Block], calendar: Calendar = AppCalendar.current) {
        let task = Self.task(of: block, in: data)
        let prefs = data.settings.planner
        restDay = prefs.isRestDay(prefs.anchorDay(containing: block.start, calendar: calendar), calendar: calendar)
        if !block.kind.isReservation && task?.habitId == nil {
            let p = prefs.following(goalId: block.goalId ?? task?.goalId, taskId: task?.id) ?? prefs
            let midnight = calendar.startOfDay(for: block.start)
            outsideHours = ![-1, 0].contains { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: midnight)!
                guard p.workDays.contains(calendar.component(.weekday, from: day)) else { return false }
                let window = p.hours(on: day, calendar: calendar).window(on: day, calendar: calendar)
                return window.start <= block.start && block.end <= window.end
            }
        }
        guard let task else { return }
        dueDate = task.dueDate
        minutes = TaskParts.schedulingMinutes(task)
        originalTitle = task.title
        waiting = task.status == .waiting && (task.waitingUntil.map { $0 > block.start } ?? true)
        booked = Set(Self.open(task.id, part: block.subtaskId, in: data.blocks).map(\.id))
        guard !block.kind.isReservation else { return }
        let byId = Dictionary(data.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for step in TaskRules.blockers(task, byId: byId) {
            if !Self.open(step.id, part: nil, in: data.blocks).isEmpty { bookedSteps.insert(step.id) }
            if Self.open(step.id, part: nil, in: blocks).contains(where: { $0.end > block.start }) { early = step.id }
        }
        overtaken = Self.laterStep(task, block, data: data, blocks: blocks)
    }

    /// The first task that waits for `task` and is still booked ahead, before `block` ends. A missed one doesn't count.
    private static func laterStep(_ task: TaskItem, _ block: Block, data: AppData, blocks: [Block]) -> UUID? {
        let now = TimeFormat.nowOverride ?? Date()
        return data.tasks.first { t in
            t.dependsOn?.contains(task.id) == true && !t.isDone && !t.isDeleted
                && open(t.id, part: nil, in: blocks).contains { $0.end > now && $0.start < block.end }
        }?.id
    }

    static func task(of block: Block, in data: AppData) -> TaskItem? {
        (block.taskId ?? block.protectedTaskId).flatMap { id in data.tasks.first { $0.id == id } }
    }

    static func open(_ task: UUID, part: UUID?, in blocks: [Block]) -> [Block] {
        blocks.filter {
            $0.taskId == task && (part == nil || $0.subtaskId == part) && !$0.isDeleted && $0.completedAt == nil && !$0.kind.isReservation
        }
    }

    /// Why an add or move is out of date, in the owner's words; nil when it can still be kept.
    /// `vacated` are blocks this set moves or removes; `added` are its adds already accepted.
    static func staleReason(_ op: ChangeOp, basis: ProposalBasis?, data: AppData, vacated: Set<UUID>, added: [Block],
                            reopened: Set<UUID>, calendar: Calendar = AppCalendar.current) -> String? {
        guard op.kind != .remove, let block = op.after else { return nil }
        let task = task(of: block, in: data)
        let name = task?.title ?? block.title
        if let task {
            if task.isDeleted { return "\(name) was deleted" }
            if !reopened.contains(task.id),
               task.isDone || task.subtasks.contains(where: { $0.id == block.subtaskId && $0.isDone }) {
                return "\(name) is already done"
            }
        }
        guard let basis else { return nil }
        var live = data.blocks.filter { !$0.isDeleted && !vacated.contains($0.id) && $0.id != block.id }
        live += added
        let now = ProposalBasis(block, data: data, blocks: live, calendar: calendar)
        if now.dueDate != basis.dueDate { return "\(name) has a new deadline" }
        if now.minutes != basis.minutes { return "\(name) has a new length" }
        if let task, TaskRules.hasHappened(task, now: TimeFormat.nowOverride ?? Date(), calendar: calendar, leavePastEventsAlone: data.settings.planner.leavePastEventsAlone) {
            return "\(name) has already happened"
        }
        if now.waiting && !basis.waiting { return "\(name) is waiting" }
        if op.kind == .add, !block.kind.isReservation, let task,
           !now.booked.subtracting(basis.booked).subtracting(vacated).subtracting([block.id]).isEmpty {
            var have = open(task.id, part: block.subtaskId, in: live)
            var need = task.subtasks.first { $0.id == block.subtaskId }?.estimateMinutes ?? BlockLength.required(for: task)
            if let routine = task.routine {
                need = routine.minutes * routine.timesPerWeek
                have = have.filter { calendar.isDate($0.start, equalTo: block.start, toGranularity: .weekOfYear) }
            }
            if have.reduce(0, { $0 + $1.minutes }) >= need { return "\(name) is already booked" }
        }
        if now.restDay && !basis.restDay { return "\(name) falls on a rest day" }
        if now.outsideHours && !basis.outsideHours && op.handPlaced != true { return "\(name) is outside your work hours" }
        return outOfOrder(name, basis: basis, now: now, data: data)
    }

    private static func outOfOrder(_ name: String, basis: ProposalBasis, now: ProposalBasis, data: AppData) -> String? {
        let unbooked = basis.bookedSteps.subtracting(now.bookedSteps)
        if let step = (basis.early == nil ? now.early : nil) ?? unbooked.first,
           let before = data.tasks.first(where: { $0.id == step && !$0.isDone && !$0.isDeleted }) {
            return "\(name) would come before \(before.title)"
        }
        if basis.overtaken == nil, let later = now.overtaken.flatMap({ id in data.tasks.first { $0.id == id } }) {
            return "\(name) would end after \(later.title) starts"
        }
        return nil
    }

    /// Why `op` breaks the order of steps once only `accepted` goes through: a step it relied on may have been refused.
    static func orderReason(_ op: ChangeOp, basis: ProposalBasis?, data: AppData, accepted: [ChangeOp]) -> String? {
        guard op.kind != .remove, let block = op.after, let basis, let task = task(of: block, in: data) else { return nil }
        let left = Set(accepted.compactMap { $0.before?.id })
        let blocks = data.blocks.filter { !$0.isDeleted && !left.contains($0.id) && $0.id != block.id }
            + accepted.compactMap(\.after).filter { $0.id != block.id }
        // Check the final subset, not just the original plan. Yesterday's missed step is not a booking.
        let now = TimeFormat.nowOverride ?? Date()
        for id in task.dependsOn ?? [] {
            guard let step = data.tasks.first(where: { $0.id == id && !$0.isDeleted && !$0.isDone }) else { continue }
            let times = open(id, part: nil, in: blocks).filter { $0.end > now }
            if times.isEmpty || times.contains(where: { $0.end > block.start }) {
                return "\(task.title) would come before \(step.title)"
            }
        }
        return outOfOrder(task.title, basis: basis, now: ProposalBasis(block, data: data, blocks: blocks), data: data)
    }
}
