import XCTest
@testable import DoBearCore

final class TaskRulesTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func index(_ ts: [TaskItem]) -> [UUID: TaskItem] { Dictionary(uniqueKeysWithValues: ts.map { ($0.id, $0) }) }

    func testDependencyLocksUntilPrerequisiteDone() {
        var a = TaskItem(title: "A")
        var b = TaskItem(title: "B")
        b = TaskRules.addingDependency(b, on: a.id, byId: index([a, b]))!
        XCTAssertTrue(TaskRules.isLocked(b, byId: index([a, b])))
        XCTAssertFalse(TaskRules.schedulable(b, byId: index([a, b]), now: now))
        a.completedAt = now
        XCTAssertFalse(TaskRules.isLocked(b, byId: index([a, b])))
        XCTAssertTrue(TaskRules.justUnlocked(b, byId: index([a, b]), now: now.addingTimeInterval(60)))
        XCTAssertFalse(TaskRules.justUnlocked(b, byId: index([a, b]), now: now.addingTimeInterval(3 * 86_400)))
        XCTAssertTrue(TaskRules.schedulable(b, byId: index([a, b]), now: now))
    }

    func testDeletedPrerequisiteDoesNotLock() {
        var a = TaskItem(title: "A"); a.deletedAt = now
        var b = TaskItem(title: "B"); b.dependsOn = [a.id]
        XCTAssertFalse(TaskRules.isLocked(b, byId: index([a, b])))
    }

    func testCyclePrevention() {
        let a = TaskItem(title: "A")
        var b = TaskItem(title: "B"); b.dependsOn = [a.id]
        var c = TaskItem(title: "C"); c.dependsOn = [b.id]
        let byId = index([a, b, c])
        XCTAssertFalse(TaskRules.canDepend(a.id, on: c.id, byId: byId))   // a→c→b→a
        XCTAssertFalse(TaskRules.canDepend(a.id, on: a.id, byId: byId))
        XCTAssertNil(TaskRules.addingDependency(a, on: b.id, byId: byId))
        XCTAssertTrue(TaskRules.canDepend(c.id, on: a.id, byId: byId))
    }

    func testEitherOrClosesSiblingsAndUndoes() {
        var (a, b) = TaskRules.linkChoice(TaskItem(title: "A"), TaskItem(title: "B"))
        var c = TaskItem(title: "C"); c.choiceGroupId = a.choiceGroupId
        var tasks = [a, b, c]
        let changed = TaskRules.toggle(a.id, in: tasks, now: now)
        XCTAssertEqual(changed.count, 3)
        for t in changed { tasks[tasks.firstIndex { $0.id == t.id }!] = t }
        (a, b, c) = (tasks[0], tasks[1], tasks[2])
        XCTAssertTrue(a.isDone && b.isDone && c.isDone)
        XCTAssertNil(a.skippedFor)
        XCTAssertEqual(b.skippedFor, a.id)
        XCTAssertEqual(TaskRules.skippedLabel(b, byId: index(tasks)), "Skipped (chose A)")
        // Reopen A restores the skipped siblings.
        for t in TaskRules.toggle(a.id, in: tasks, now: now) { tasks[tasks.firstIndex { $0.id == t.id }!] = t }
        XCTAssertTrue(tasks.allSatisfy { !$0.isDone && $0.skippedFor == nil })
    }

    func testEitherOrKeepsAlreadyDoneSibling() {
        var (a, b) = TaskRules.linkChoice(TaskItem(title: "A"), TaskItem(title: "B"))
        b.completedAt = now.addingTimeInterval(-60)
        let changed = TaskRules.toggle(a.id, in: [a, b], now: now)
        XCTAssertEqual(changed.map(\.id), [a.id])
        a = changed[0]
        XCTAssertTrue(a.isDone)
    }

    func testWaitingResurfacesAndDropsFromScheduling() {
        let t = TaskRules.markWaiting(TaskItem(title: "Ship"), on: "Robin's review", until: now.addingTimeInterval(3600))
        XCTAssertEqual(TaskRules.status(t, now: now), .waiting)
        XCTAssertFalse(TaskRules.schedulable(t, byId: index([t]), now: now))
        XCTAssertEqual(TaskRules.status(t, now: now.addingTimeInterval(7200)), .open)
        XCTAssertEqual(TaskRules.status(TaskRules.unblock(t), now: now), .open)
        XCTAssertEqual(t.waitingOn, "Robin's review")
    }

    func testOldJSONDecodes() throws {
        let json = #"{"id":"5A000000-0000-0000-0000-000000000009","title":"x","notes":"","subtasks":[],"estimateMinutes":30,"tags":[],"isPrivate":false,"createdAt":0,"updatedAt":0}"#
        let t = try JSONDecoder().decode(TaskItem.self, from: Data(json.utf8))
        XCTAssertNil(t.status); XCTAssertNil(t.dependsOn); XCTAssertNil(t.listId)
        let data = try JSONEncoder().encode(AppData())
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("taskLists"))
        XCTAssertNil(try JSONDecoder().decode(AppData.self, from: data).taskLists)
    }

    func testProgress() {
        let t = TaskItem(title: "x", subtasks: [Subtask(title: "a", isDone: true), Subtask(title: "b")])
        XCTAssertEqual(TaskRules.progress(t)?.done, 1)
        XCTAssertNil(TaskRules.progress(TaskItem(title: "y")))
    }
}
