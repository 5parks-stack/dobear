import Foundation

/// Decides which ops of a reviewed change set can still be applied. Each op is checked on its own, so one op
/// whose block changed (or whose slot is now taken) is skipped instead of throwing the whole plan away.
public enum ChangeSetAcceptance {
    public enum SkipReason: Sendable, Equatable { case changed, occupied, stale(String) }
    public struct Result: Sendable {
        public var accepted: [ChangeOp]
        public var skipped: [(op: ChangeOp, reason: SkipReason)]
        public var acceptedIds: Set<UUID> { Set(accepted.map(\.id)) }
        /// "2 changes skipped: blocks changed" (nil when nothing was skipped).
        public var notice: String? {
            var lines: [String] = []
            for case .stale(let line) in skipped.map(\.reason) where !lines.contains(line) { lines.append(line) }
            let other = skipped.filter { $0.reason == .changed || $0.reason == .occupied }
            if !other.isEmpty {
                let n = other.count
                let why = other.contains { $0.reason == .changed } ? "blocks changed" : "time taken"
                lines.append("\(n) \(n == 1 ? "change" : "changes") skipped: \(why)")
            }
            return lines.isEmpty ? nil : lines.joined(separator: ". ")
        }
    }

    /// The fields a plan relies on. Mirror bookkeeping (`calendarEventId`, `updatedAt`) and title sync don't make an op stale.
    public static func sameSlot(_ a: Block, _ b: Block) -> Bool {
        a.id == b.id && a.start == b.start && a.end == b.end && a.deletedAt == nil && b.deletedAt == nil
            && a.completedAt == b.completedAt && a.taskId == b.taskId && a.subtaskId == b.subtaskId
            && a.kind == b.kind && a.isPinned == b.isPinned
    }

    /// A reviewed partial move can go stale when the task or its surrounding protection changes.
    public static func stillMatchesTask(_ op: ChangeOp, source: ChangeSource, data: AppData) -> Bool {
        if source == .rule, let after = op.after, let partId = after.subtaskId, let taskId = after.taskId,
           !data.tasks.contains(where: { task in
               task.id == taskId && !task.isDeleted && !task.isDone &&
                   task.subtasks.contains(where: { $0.id == partId && !$0.isDone })
           }) { return false }
        guard source == .rule, op.kind == .move, op.resizeAllowed == true,
              let before = op.before, let after = op.after, after.duration != before.duration else { return true }
        let task = before.taskId.flatMap { id in data.tasks.first { $0.id == id && !$0.isDeleted } }
        let block = data.blocks.first { $0.id == before.id && !$0.isDeleted } ?? before
        return SplitPolicy.canSplit(task: task, block: block, data: data)
    }

    /// `ops` are the selected ops (block lengths already enforced). `blocks` are the live blocks; `events` the timed
    /// events the planner saw (visible calendars, mirrors hidden). User changes skip the overlap check unless `suggested`.
    /// `basis` is what held for each op when proposed; `whole` are split tasks with every part among `ops`.
    public static func evaluate(_ ops: [ChangeOp], source: ChangeSource, blocks: [Block], events: [ExternalEvent], data: AppData? = nil,
                                basis: [UUID: ProposalBasis] = [:], whole: Set<UUID> = [], reopened: Set<UUID> = [],
                                allowsProtected: ((Block, Block, [Block]) -> Bool)? = nil) -> Result {
        var ops = ops, late: [(op: ChangeOp, reason: SkipReason)] = []
        while true {
            var result = pass(ops, source: source, blocks: blocks, events: events, data: data, basis: basis, whole: whole, reopened: reopened, allowsProtected: allowsProtected)
            // A step whose earlier step was refused can't go ahead of it, and so on down the chain.
            let broken = data.map { data in
                result.accepted.compactMap { op -> (op: ChangeOp, reason: SkipReason)? in
                    guard source != .user || op.suggested == true else { return nil }
                    return ProposalBasis.orderReason(op, basis: basis[op.id], data: data, accepted: result.accepted).map { (op, .stale($0)) }
                }
            } ?? []
            guard !broken.isEmpty else { result.skipped += late; return result }
            late += broken
            let ids = Set(broken.map(\.op.id))
            ops.removeAll { ids.contains($0.id) }
        }
    }

    private static func pass(_ ops: [ChangeOp], source: ChangeSource, blocks: [Block], events: [ExternalEvent], data: AppData?,
                             basis: [UUID: ProposalBasis], whole: Set<UUID>, reopened: Set<UUID>,
                             allowsProtected: ((Block, Block, [Block]) -> Bool)?) -> Result {
        let live = blocks.filter { $0.deletedAt == nil }
        let byId = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var skipped: [(op: ChangeOp, reason: SkipReason)] = []
        var candidates: [ChangeOp] = []
        for op in ops {
            if let data, !stillMatchesTask(op, source: source, data: data) {
                skipped.append((op, .changed))
                continue
            }
            let fresh: Bool
            if let old = op.before { fresh = byId[old.id].map { sameSlot($0, old) } ?? false }
            else if let new = op.after { fresh = byId[new.id] == nil }
            else { fresh = false }
            guard fresh else { skipped.append((op, .changed)); continue }
            if let data, source != .user || op.suggested == true,
               let why = ProposalBasis.staleReason(op, basis: basis[op.id], data: data,
                                                   vacated: Set(ops.compactMap { $0.before?.id }),
                                                   added: candidates.filter { $0.kind == .add }.compactMap(\.after),
                                                   reopened: reopened) {
                skipped.append((op, .stale(why)))
            } else {
                candidates.append(op)
            }
        }
        /// Takes every part of a whole split out with any one of them.
        func dropSplits(_ accepted: inout [ChangeOp]) {
            for id in whole where skipped.contains(where: { $0.op.partOf == id }) {
                let parts = accepted.filter { $0.partOf == id }
                guard !parts.isEmpty else { continue }
                let name = parts[0].after?.title ?? "This task"
                let taken = skipped.contains { $0.op.partOf == id && $0.reason == .occupied }
                accepted.removeAll { $0.partOf == id }
                let why = SkipReason.stale(name + " was not booked" + (taken ? ". One part’s time was taken" : ""))
                for i in skipped.indices where skipped[i].op.partOf == id && skipped[i].reason == .occupied { skipped[i].reason = why }
                skipped += parts.map { ($0, why) }
            }
        }
        dropSplits(&candidates)
        guard source != .user || candidates.contains(where: { $0.suggested == true }) else {
            return Result(accepted: candidates, skipped: skipped)
        }
        // Coach leaves the gap itself unless the owner named the time, so here only a real overlap refuses its change.
        let buffer = source == .ai ? 0 : Double(data?.settings.planner.bufferMinutes ?? 0) * 60
        let timed = events.filter { $0.occupiesTime && $0.end > $0.start }
        // Fixed point: an op that moves into a slot another (skipped) op was meant to free must be skipped too.
        var accepted = candidates
        while true {
            let vacated = Set(accepted.compactMap { $0.before?.id })
            var occupied = live.filter { !vacated.contains($0.id) }
            var next: [ChangeOp] = [], bumped: [ChangeOp] = []
            for op in accepted {
                guard let b = op.after else { next.append(op); continue }
                guard b.end > b.start else { bumped.append(op); continue }
                let clash = occupied.contains { o in
                    o.start < b.end && o.end > b.start && o.id != b.id
                        // A protected window that holds the block is its container, not a conflict.
                        && !(o.kind == .protected && !b.kind.isReservation && o.start <= b.start && b.end <= o.end
                             && (allowsProtected?(b, o, occupied) ?? true))
                } || timed.contains { $0.start < b.end.addingTimeInterval(buffer) && $0.end.addingTimeInterval(buffer) > b.start }
                if clash && (source != .user || op.suggested == true) { bumped.append(op) } else { next.append(op); occupied.append(b) }
            }
            if bumped.isEmpty { return Result(accepted: next, skipped: skipped) }
            skipped += bumped.map { ($0, SkipReason.occupied) }
            accepted = next
            dropSplits(&accepted)
        }
    }
}
