import Foundation
import XCTest
@testable import DoBearCore

/// Final review: runs against a COPY of your own store (set `DOBEAR_STORE` to a copy; never the live file).
/// The file is copied again into a temp folder, so even the given copy is left untouched.
final class RealStoreUpgradeTests: XCTestCase {
    private func copyOfStore() throws -> (URL, URL) {
        guard let path = ProcessInfo.processInfo.environment["DOBEAR_STORE"] else { throw XCTSkip("set DOBEAR_STORE to a copy of store.json") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("store.json")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: url)
        return (dir, url)
    }

    private func ids(_ d: AppData) -> [String: Set<UUID>] {
        ["tasks": Set(d.tasks.map(\.id)), "goals": Set(d.goals.map(\.id)), "milestones": Set(d.milestones.map(\.id)),
         "blocks": Set(d.blocks.map(\.id)), "sessions": Set(d.sessions.map(\.id)), "seasons": Set(d.seasons.map(\.id))]
    }

    @MainActor func testRealStoreUpgradesOnceAndKeepsEveryRecord() throws {
        let (dir, url) = try copyOfStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let originalBytes = try Data(contentsOf: url)
        let original = try DataStore.decoder.decode(AppData.self, from: originalBytes)
        let peek = try JSONSerialization.jsonObject(with: originalBytes) as! [String: Any]
        let storedVersion = peek["schemaVersion"] as? Int ?? 1

        let first = DataStore(fileURL: url, buildTag: nil)
        XCTAssertNil(first.safeMode)
        let upgraded = first.data
        XCTAssertEqual(upgraded.schemaVersion, StoreMigrations.currentSchemaVersion)
        XCTAssertEqual(ids(upgraded), ids(original))
        XCTAssertEqual(upgraded.tasks.filter(\.isDeleted).count, original.tasks.filter(\.isDeleted).count)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
        let backup = try XCTUnwrap(backups.first { $0.hasPrefix("store-v\(storedVersion)-") })
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("backups").appendingPathComponent(backup)), originalBytes)

        let before = Dictionary(uniqueKeysWithValues: original.tasks.map { ($0.id, $0) })
        var converted: [TaskItem] = []
        for t in upgraded.tasks {
            let old = try XCTUnwrap(before[t.id])
            XCTAssertEqual(t.title, old.title)
            XCTAssertEqual(t.isDone, old.isDone, t.title)
            XCTAssertEqual(t.isDeleted, old.isDeleted, t.title)
            // Every original subtask is kept with its id.
            XCTAssertEqual(Array(t.subtasks.prefix(old.subtasks.count)).map(\.id), old.subtasks.map(\.id), t.title)
            if t.subtasks.contains(where: { $0.progressRole != nil }) {
                converted.append(t)
                XCTAssertEqual(t.subtasks.filter { $0.progressRole == .doneSoFar }.count, 1)
                XCTAssertEqual(t.subtasks.filter { $0.progressRole == .remaining }.count, 1)
                XCTAssertNil(t.progress)
            }
        }
        print("REAL-STORE v\(storedVersion)→v\(upgraded.schemaVersion): tasks \(upgraded.tasks.count) (live \(upgraded.tasks.filter { !$0.isDeleted }.count)), goals \(upgraded.goals.count), milestones \(upgraded.milestones.count), blocks \(upgraded.blocks.count), sessions \(upgraded.sessions.count); converted \(converted.count): " +
              converted.map { t in "\(t.title.prefix(30)) " + t.subtasks.filter { $0.progressRole != nil }.map { "\($0.title)=\($0.estimateMinutes ?? 0)m" }.joined(separator: "/") }.joined(separator: "; "))

        // Credit is unchanged by the conversion (no double counting, nothing lost).
        let oldIndex = TimeCredit.Index(blocks: original.blocks, sessions: original.sessions)
        let newIndex = TimeCredit.Index(blocks: upgraded.blocks, sessions: upgraded.sessions)
        for t in upgraded.tasks {
            let old = try XCTUnwrap(before[t.id])
            XCTAssertEqual(TimeCredit.creditedSeconds(t, index: newIndex) / 60,
                           TimeCredit.creditedSeconds(old, index: oldIndex) / 60, accuracy: 1.0, t.title)
        }

        // Idempotent: a second open changes nothing and adds no parts or backups.
        let afterFirst = try Data(contentsOf: url)
        let second = DataStore(fileURL: url, buildTag: nil)
        XCTAssertNil(second.safeMode)
        XCTAssertEqual(second.data.tasks, upgraded.tasks)
        XCTAssertEqual(ids(second.data), ids(upgraded))
        XCTAssertEqual(try Data(contentsOf: url), afterFirst)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path).count, backups.count)
        var again = second.data
        try StoreMigrations.migrate(&again, from: 2)
        XCTAssertEqual(again.tasks, upgraded.tasks)
    }

    // MARK: Reminders with a fake list (mirrors EventKitRemindersService.merge)

    private final class FakeList {
        struct Item { var task: TaskItem; var owner: UUID? }
        var items: [String: Item] = [:]
        var created = 0, updated = 0, removed = 0
        var review = SyncDeletionReview()

        func remote() -> [ReminderMerge.Remote] {
            items.keys.sorted().map { ReminderMerge.Remote(task: items[$0]!.task, owner: items[$0]!.owner) }
        }

        func sync(_ tasks: [TaskItem], now: Date) throws -> [TaskItem] {
            let remote = remote()
            let parts = PartReminderSync(tasks: tasks, remote: remote)
            var plan = try ReminderMerge.plan(local: parts.outbound, now: now, review: review) { remote }
            review = plan.review
            if remote.isEmpty && parts.outbound.contains(where: { !$0.isDeleted && $0.reminderId != nil }) { return tasks }
            parts.reconcile(&plan, remote: remote, now: now, writable: true)
            for id in plan.deletes { items[id] = nil; removed += 1 }
            for i in plan.writes {
                var t = plan.tasks[i]
                let id: String
                if let existing = t.reminderId, items[existing] != nil { id = existing; updated += 1 }
                else { id = "fake-\(UUID().uuidString)"; created += 1}
                var snap = TaskItem(title: t.title, notes: t.notes, dueDate: t.dueDate, completedAt: t.completedAt,
                                    reminderId: id, now: now)
                snap.updatedAt = now
                items[id] = Item(task: snap, owner: items[id]?.owner ?? t.id)
                t.reminderId = id
                t.reminderSyncBase = ReminderSyncBase(local: t, remote: snap)
                plan.tasks[i] = t
            }
            return parts.collapse(plan.tasks, now: now)
        }

        func edit(_ id: String, _ body: (inout TaskItem) -> Void) {
            guard var item = items[id] else { return }
            body(&item.task)
            item.task.updatedAt = Date()
            items[id] = item
        }
    }

    @MainActor func testRealTasksPartSyncWithAFakeList() throws {
        let (dir, url) = try copyOfStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var tasks = DataStore(fileURL: url, buildTag: nil).data.tasks
        let list = FakeList()
        // Seed the list with what Round 1 left there: one reminder per linked live task.
        for t in tasks where !t.isDeleted && !t.isPrivate {
            guard let id = t.reminderId else { continue }
            var snap = TaskItem(title: t.reminderSyncBase?.remote.title ?? t.title, notes: t.reminderSyncBase?.remote.notes ?? t.notes,
                                dueDate: t.reminderSyncBase?.remote.dueDate ?? t.dueDate,
                                completedAt: t.reminderSyncBase.map { $0.remote.completedAt } ?? t.completedAt, reminderId: id, now: t.createdAt)
            snap.updatedAt = t.updatedAt
            list.items[id] = .init(task: snap, owner: t.id)
        }
        let seeded = list.items.count
        let liveBefore = tasks.filter { !$0.isDeleted }.count
        let expectedParts = tasks.filter { !$0.isDeleted && !$0.isPrivate && !$0.isDone }.flatMap(\.subtasks)
            .filter { !$0.isDone && $0.progressRole != .doneSoFar }.count

        let beforePass1 = tasks
        tasks = try list.sync(tasks, now: Date())
        // Nothing changed in Reminders, so no task or checklist item changes its done state.
        for t in tasks {
            let old = try XCTUnwrap(beforePass1.first { $0.id == t.id })
            XCTAssertEqual(t.isDone, old.isDone, t.title)
            XCTAssertEqual(t.subtasks.map(\.isDone), old.subtasks.map(\.isDone), t.title)
        }
        XCTAssertEqual(list.removed, 0)
        XCTAssertEqual(tasks.filter { !$0.isDeleted }.count, liveBefore, "no local tombstones")
        XCTAssertEqual(list.created, expectedParts)
        XCTAssertEqual(list.items.count, seeded + expectedParts)
        let partIds = tasks.flatMap(\.subtasks).compactMap(\.reminderId)
        XCTAssertEqual(Set(partIds).count, partIds.count, "one reminder per part")
        XCTAssertTrue(tasks.flatMap(\.subtasks).filter { $0.progressRole == .doneSoFar }.allSatisfy { $0.reminderId == nil })
        XCTAssertFalse(tasks.contains { $0.title.contains(" › ") }, "part reminders never import as tasks")
        print("REAL-REMINDERS pass1: seeded \(seeded), created \(list.created) part reminders, updated \(list.updated), removed \(list.removed)")

        // A second pass is quiet.
        let created = list.created
        tasks = try list.sync(tasks, now: Date())
        XCTAssertEqual(list.created, created)
        XCTAssertEqual(list.removed, 0)

        // Lost part ids (crash before save) and reminders without our URL: relinked, never duplicated.
        var lost = tasks
        for i in lost.indices { for j in lost[i].subtasks.indices { lost[i].subtasks[j].reminderId = nil; lost[i].subtasks[j].reminderSyncBase = nil } }
        for key in list.items.keys where list.items[key]!.task.title.contains(" › ") { list.items[key]!.owner = nil }
        let relinked = try list.sync(lost, now: Date())
        XCTAssertEqual(list.created, created, "relink by title, no duplicates")
        XCTAssertEqual(relinked.flatMap(\.subtasks).compactMap(\.reminderId).sorted(), partIds.sorted())
        tasks = relinked

        // Ticking the parent in Reminders ticks its parts; ticking the last part ticks the parent.
        if let parent = tasks.first(where: { !$0.isDeleted && !$0.isDone && $0.subtasks.count >= 2 && $0.reminderId != nil }) {
            list.edit(parent.reminderId!) { $0.completedAt = Date() }
            tasks = try list.sync(tasks, now: Date())
            let t = try XCTUnwrap(tasks.first { $0.id == parent.id })
            XCTAssertTrue(t.isDone)
            XCTAssertTrue(t.subtasks.allSatisfy(\.isDone))
            for part in t.subtasks { if let id = part.reminderId { XCTAssertTrue(list.items[id]!.task.isDone) } }
        }
        if let parent = tasks.first(where: { !$0.isDeleted && !$0.isDone && $0.subtasks.filter { !$0.isDone }.count >= 1 && $0.reminderId != nil
                                             && $0.subtasks.filter { !$0.isDone }.allSatisfy { $0.reminderId != nil } }) {
            for part in parent.subtasks where !part.isDone { list.edit(part.reminderId!) { $0.completedAt = Date() } }
            tasks = try list.sync(tasks, now: Date())
            let t = try XCTUnwrap(tasks.first { $0.id == parent.id })
            XCTAssertTrue(t.isDone)
            XCTAssertTrue(list.items[t.reminderId!]!.task.isDone)
        }

        // Round 1 cap: a big remote loss is held for confirmation, nothing is deleted locally.
        let liveNow = tasks.filter { !$0.isDeleted }.count
        let victims = list.items.keys.sorted().prefix(list.items.count / 3)
        for k in victims { list.items[k] = nil }
        tasks = try list.sync(tasks, now: Date())
        XCTAssertEqual(tasks.filter { !$0.isDeleted }.count, liveNow)
        XCTAssertFalse(list.review.pending.isEmpty)
        print("REAL-REMINDERS cap: removed \(victims.count) remote, held \(list.review.pending.count) deletions")
    }
}
