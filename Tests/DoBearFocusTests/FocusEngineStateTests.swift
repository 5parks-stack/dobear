import Combine
import DoBearCore
@testable import DoBearFocus
import XCTest

@MainActor final class FocusEngineStateTests: XCTestCase {
    func session(locked: Bool = false, block: UUID? = nil, task: UUID? = nil) -> FocusSession {
        FocusSession(title: "Write", blockId: block, taskId: task, plannedMinutes: 25, blocking: .off, locked: locked,
                     blockedApps: [], blockedDomains: [], sound: .off)
    }

    func testStartPauseResumeComplete() {
        var persisted: [FocusSession] = []
        var chimes = 0
        let e = FocusEngine(chime: { _ in
            XCTAssertNotNil(persisted.last?.end)
            chimes += 1
        })
        e.persist = { s, _ in persisted.append(s) }
        e.start(session())
        XCTAssertNotNil(e.session)
        e.pause(); XCTAssertTrue(e.isPaused)
        e.resume(); XCTAssertFalse(e.isPaused)
        e.complete()
        XCTAssertEqual(chimes, 1)
        XCTAssertNil(e.session)
        XCTAssertNotNil(persisted.last?.end)
        XCTAssertNil(persisted.last?.deletedAt)
    }

    func testCancelRecordsTombstoneAndLockBlocksExit() {
        let e = FocusEngine(chime: { _ in })
        var last: FocusSession?
        e.persist = { s, _ in last = s }
        e.start(session())
        e.cancel()
        XCTAssertNil(e.session)
        XCTAssertNotNil(last?.deletedAt)
        e.start(session(locked: true))
        e.cancel(); e.complete()
        XCTAssertNotNil(e.session, "a locked session has no early exit")
        XCTAssertTrue(e.endBecauseWorkDone(), "ticking off the work ends even a locked session")
        XCTAssertNil(e.session)
        XCTAssertNotNil(last?.end)
        XCTAssertNil(last?.deletedAt, "recorded, not discarded")
        XCTAssertFalse(e.endBecauseWorkDone(), "no session, nothing to end")
    }

    func testCheckmarkCompletesLinkedWorkEvenBeforeTimerExpires() {
        let task = TaskItem(title: "Draft")
        let block = Block(title: task.title, taskId: task.id, start: Date(), end: Date().addingTimeInterval(1800))
        let s = session(block: block.id, task: task.id)
        guard case .task(let id) = FocusEngine.checkmarkTarget(s, blocks: [block], tasks: [task]) else {
            return XCTFail("Expected the linked task")
        }
        let done = TaskRules.setDone(id, done: true, tasks: [task], blocks: [block], now: Date())
        XCTAssertTrue(done.tasks.first?.isDone == true)
        XCTAssertNotNil(done.blocks.first?.completedAt)
        XCTAssertTrue(FocusEngine.workDone(s, blocks: done.blocks, tasks: done.tasks))
        XCTAssertEqual(FocusEngine.checkmarkTarget(session(), blocks: [block], tasks: [task]), .timer)
        XCTAssertEqual(FocusEngine.checkmarkTarget(session(block: block.id), blocks: [block], tasks: [task]), .task(task.id))
        var withPart = task
        let part = Subtask(title: "Section")
        withPart.subtasks = [part]
        var partSession = s
        partSession.subtaskId = part.id
        XCTAssertEqual(FocusEngine.checkmarkTarget(partSession, blocks: [block], tasks: [withPart]), .part(task.id, part.id))
        XCTAssertEqual(FocusEngine.checkmarkTarget(partSession, blocks: [block], tasks: [task]), .timer)
    }

    func testWorkDoneRules() {
        var block = Block(title: "B", start: Date(), end: Date().addingTimeInterval(1800))
        var task = TaskItem(title: "T")
        let unlocked = session(block: block.id, task: task.id)
        let locked = session(locked: true, block: block.id, task: task.id)
        XCTAssertFalse(FocusEngine.workDone(unlocked, blocks: [block], tasks: [task]))
        // Completion ends both.
        var doneBlock = block; doneBlock.completedAt = Date()
        XCTAssertTrue(FocusEngine.workDone(unlocked, blocks: [doneBlock], tasks: [task]))
        XCTAssertTrue(FocusEngine.workDone(locked, blocks: [doneBlock], tasks: [task]))
        var doneTask = task; doneTask.completedAt = Date()
        XCTAssertTrue(FocusEngine.workDone(locked, blocks: [block], tasks: [doneTask]))
        // Deletion ends an unlocked session only.
        block.deletedAt = Date()
        XCTAssertTrue(FocusEngine.workDone(unlocked, blocks: [block], tasks: [task]))
        XCTAssertFalse(FocusEngine.workDone(locked, blocks: [block], tasks: [task]), "deletion is no escape from a lock")
        task.deletedAt = Date()
        XCTAssertFalse(FocusEngine.workDone(locked, blocks: [], tasks: [task]))
        XCTAssertTrue(FocusEngine.workDone(unlocked, blocks: [], tasks: [task]))
        // Started from a block whose task was deleted earlier: it used to end in a second and open the result card.
        task.deletedAt = unlocked.start.addingTimeInterval(-3600); block.deletedAt = nil
        XCTAssertFalse(FocusEngine.workDone(unlocked, blocks: [block], tasks: [task]))
    }
}

@MainActor final class FocusEngineEndedTests: XCTestCase {
    func session(locked: Bool = false, task: UUID? = nil) -> FocusSession {
        FocusSession(title: "Run", taskId: task, plannedMinutes: 25, blocking: .off, locked: locked,
                     blockedApps: [], blockedDomains: [], sound: .off)
    }

    /// Every end path fires `ended` exactly once, after the session is cleared and recorded.
    func testEndedFiresOncePerEndPath() {
        let paths: [(String, Bool, (FocusEngine) -> Void)] = [
            ("complete", false, { $0.complete() }),
            ("cancel", false, { $0.cancel() }),
            ("work done", false, { $0.endBecauseWorkDone() }),
            ("locked work done", true, { $0.endBecauseWorkDone() }),
        ]
        for (name, locked, end) in paths {
            let e = FocusEngine(chime: { _ in })
            var persisted = 0
            e.persist = { s, _ in if s.end != nil { persisted += 1 } }
            var fired: [FocusSession] = []
            let c = e.ended.sink { s in
                XCTAssertNil(e.session, "\(name): session cleared before ended")
                XCTAssertEqual(persisted, 1, "\(name): recorded before ended")
                fired.append(s)
            }
            e.start(session(locked: locked))
            end(e)
            end(e)  // a second end request is a no-op
            e.complete(); e.cancel(); e.endBecauseWorkDone()
            XCTAssertEqual(fired.count, 1, name)
            XCTAssertNotNil(fired.first?.end, name)
            c.cancel()
        }
    }

    func testLockedSessionEndsWhenItsTaskIsCompleted() {
        let taskId = UUID()
        let s = session(locked: true, task: taskId)
        var task = TaskItem(title: "Run")
        task.id = taskId
        XCTAssertFalse(FocusEngine.workDone(s, blocks: [], tasks: [task]))
        task.completedAt = Date()
        XCTAssertTrue(FocusEngine.workDone(s, blocks: [], tasks: [task]))
        let e = FocusEngine(chime: { _ in })
        var fired = 0
        let c = e.ended.sink { _ in fired += 1 }
        e.start(s)
        e.complete(); e.cancel()
        XCTAssertEqual(fired, 0, "locked: no early exit")
        e.endBecauseWorkDone()
        XCTAssertEqual(fired, 1)
        c.cancel()
    }
}

/// QA: a session left open by a quit or crash is closed on launch, never the live one.
final class FocusOrphanTests: XCTestCase {
    func testHoldsOrphansAtCheckpoint() {
        let now = Date()
        var long = FocusSession(title: "Old", start: now.addingTimeInterval(-7200), plannedMinutes: 25)
        long.pausedSeconds = 60
        let recent = FocusSession(title: "Recent", start: now.addingTimeInterval(-300), plannedMinutes: 25)
        let live = FocusSession(title: "Live", start: now.addingTimeInterval(-60), plannedMinutes: 25)
        var done = FocusSession(title: "Done", start: now.addingTimeInterval(-9000), plannedMinutes: 25)
        done.end = now.addingTimeInterval(-8000)
        long.updatedAt = long.start.addingTimeInterval(660)
        var data = AppData()
        data.sessions = [long, recent, live, done]
        XCTAssertEqual(FocusEngine.holdInterrupted(&data, live: live.id, now: now), 2)
        XCTAssertEqual(data.sessions, [live, done])
        XCTAssertEqual(data.interruptedSessions?.first?.end, long.updatedAt)
        XCTAssertEqual(FocusEngine.holdInterrupted(&data, live: live.id, now: now), 0)
    }

    func testLockedBreakTargets() {
        var s = FocusSession(title: "Work", plannedMinutes: 45, locked: true, blockedApps: ["chat"], blockedDomains: ["example.org"])
        XCTAssertEqual(FocusEngine.targets(s, onBreak: true), s)
        s.breakPreset = BlockPreset(name: "Games", apps: ["game"], domains: ["game.example"])
        let b = FocusEngine.targets(s, onBreak: true)
        XCTAssertEqual(b.blockedApps, ["game"])
        XCTAssertEqual(b.blockedDomains, ["game.example"])
        XCTAssertTrue(b.locked)
        XCTAssertEqual(FocusEngine.targets(s, onBreak: false), s)
    }
}

@MainActor final class FocusRestartRoundTests: XCTestCase {
    func session() -> FocusSession {
        FocusSession(title: "Write", plannedMinutes: 100, blocking: .off, locked: false, blockedApps: [], blockedDomains: [], sound: .off)
    }

    func testRestartRoundRewindsOnlyCurrentPhase() {
        var s = session()
        s.pomodoro = .classic  // 25 work / 5 break x4
        let start = s.start
        // Round 2, 10 minutes in: elapsed = 25 + 5 + 10 minutes.
        let elapsed = 40.0 * 60
        guard let r = FocusEngine.rewound(s, elapsed: elapsed) else { return XCTFail("rewind") }
        XCTAssertEqual(r.id, s.id)
        XCTAssertEqual(r.start, start, "same session")
        XCTAssertEqual(r.pausedSeconds, 10 * 60, "time spent this round is not focus time")
        let after = elapsed - (r.pausedSeconds - s.pausedSeconds)
        let p = r.pomodoro!
        XCTAssertEqual(p.phase(atElapsed: after)?.round, 2, "still round 2")
        XCTAssertEqual(p.phase(atElapsed: after)?.kind, PomodoroPhaseKind.work)
        XCTAssertEqual(after, p.phase(atElapsed: after)!.start, "back to 0:00 of this round")
        XCTAssertEqual(p.completedRounds(elapsed: after), 1, "completed rounds kept")
        XCTAssertEqual(p.workSeconds(elapsed: after), 25 * 60, "focus counted only for the finished round")
        // Nothing to rewind at the very start of a phase, or for continuous sessions.
        XCTAssertNil(FocusEngine.rewound(s, elapsed: 30 * 60))
        XCTAssertNil(FocusEngine.rewound(session(), elapsed: 600))
    }

    func testInterruptedRestartExcludesTimeSpentPaused() async throws {
        let e = FocusEngine(chime: { _ in })
        var data = AppData()
        e.persist = { value, spans in
            data.sessions = [value]
            data.activity[value.id] = spans
        }
        var s = session()
        s.pomodoro = .classic
        s.start = Date().addingTimeInterval(-120)
        e.start(s)
        defer { e.cancel() }
        e.pause()
        let pausedBy = Date()
        try await Task.sleep(for: .milliseconds(50))
        e.restartRound()
        XCTAssertEqual(FocusEngine.holdInterrupted(&data, live: nil, now: Date()), 1)
        let held = try XCTUnwrap(data.interruptedSessions?.first)
        XCTAssertLessThanOrEqual(try XCTUnwrap(held.end), pausedBy)
    }

    func testPausedRestartRestoresTotalRemaining() {
        let e = FocusEngine(chime: { _ in })
        var s = session()
        s.pomodoro = .classic
        s.start = Date().addingTimeInterval(-120)
        e.start(s)
        defer { e.cancel() }
        e.pause()
        e.restartRound()
        XCTAssertTrue(e.isPaused)
        XCTAssertEqual(e.remaining, FocusEngine.plannedSeconds(s), accuracy: 1)
    }

    func testRestartRoundOnLiveEngine() {
        let e = FocusEngine(chime: { _ in })
        var s = session(); s.pomodoro = .classic
        e.start(s)
        e.pause()
        e.restartRound()  // under a second in: nothing to rewind beyond the elapsed fraction
        XCTAssertNotNil(e.session)
        XCTAssertEqual(e.phase?.round, 1)
        XCTAssertEqual(e.phaseRemaining, 25.0 * 60, accuracy: 1)
        e.cancel()
    }
}

/// Round 2: focus reaching the allocated time ticks the task (live or at the end); less does not.
@MainActor final class FocusTimeRuleTests: XCTestCase {
    func testTimeAloneDoesNotComplete() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let t = TaskItem(title: "Essay", estimateMinutes: 60)
        let b = Block(title: "Essay", taskId: t.id, start: start, end: start.addingTimeInterval(3600))
        let s = FocusSession(title: "Essay", blockId: b.id, start: start, plannedMinutes: 60)
        XCTAssertFalse(FocusEngine.workDone(s, blocks: [b], tasks: [t]))
        // Once the task is ticked (its blocks follow), the session's work is done: it ends, also when locked.
        var done = t; done.completedAt = start.addingTimeInterval(3600)
        let synced = TaskRules.syncedBlocks(for: [done], blocks: [b], now: start.addingTimeInterval(3600))
        var locked = s; locked.locked = true
        XCTAssertTrue(FocusEngine.workDone(locked, blocks: synced, tasks: [done]))
    }

    func testLiveWorkSecondsIgnoresPausesAndIdleEngine() {
        let e = FocusEngine(chime: { _ in })
        XCTAssertEqual(e.liveWorkSeconds(), 0)
        e.start(FocusSession(title: "x", plannedMinutes: 25, blocking: .off))
        XCTAssertLessThan(e.liveWorkSeconds(), 5)
        e.pause()
        let paused = e.liveWorkSeconds(now: Date().addingTimeInterval(600))
        XCTAssertLessThan(paused, 5, "paused time is not focus")
        e.cancel()
    }

    /// Final review: a session closed as an orphan after a crash is banked into Done so far / Remaining (once).
    func testCrashOrphanIsBankedIntoParts() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        let block = Block(title: "Essay", taskId: task.id, start: now, end: now.addingTimeInterval(7200))
        var orphan = FocusSession(title: "Essay", blockId: block.id, taskId: task.id, start: now, plannedMinutes: 45,
                                  blocking: .off, now: now)
        orphan.end = nil
        var d = AppData()
        d.tasks = [task]; d.blocks = [block]; d.sessions = [orphan]
        let later = now.addingTimeInterval(3 * 3600)
        d.sessions[0].updatedAt = now.addingTimeInterval(45 * 60)
        XCTAssertEqual(FocusEngine.holdInterrupted(&d, live: nil, now: later), 1)
        XCTAssertTrue(d.sessions.isEmpty)
        XCTAssertEqual(TimeCredit.creditedMinutes(task, blocks: d.blocks, sessions: d.sessions), 0)
        d.sessions = d.interruptedSessions ?? []
        d.interruptedSessions = nil
        XCTAssertTrue(TimeCredit.bankingParts(d.sessions[0], in: &d, now: later))
        let parts = d.tasks[0].subtasks
        XCTAssertEqual(parts.map(\.title), ["Done so far", "Remaining"])
        XCTAssertEqual(parts.compactMap(\.estimateMinutes), [45, 75])
        XCTAssertFalse(d.tasks[0].isDone)
        XCTAssertEqual(d.sessions[0].subtaskId, parts[0].id)
        XCTAssertEqual(d.blocks[0].subtaskId, parts[1].id)
        XCTAssertEqual(TimeCredit.creditedMinutes(d.tasks[0], blocks: d.blocks, sessions: d.sessions), 45, accuracy: 0.01)
        XCTAssertFalse(TimeCredit.bankingParts(d.sessions[0], in: &d, now: later), "banking twice adds nothing")
        XCTAssertEqual(d.tasks[0].subtasks.compactMap(\.estimateMinutes), [45, 75])
    }
}

extension FocusEngineStateTests {
    func testFirstTickAfterSleepStopsAtTimerDeadline() throws {
        let engine = FocusEngine(chime: { _ in })
        var saved: [FocusSession] = []
        engine.persist = { session, _ in saved.append(session) }
        var old = session()
        old.start = Date().addingTimeInterval(-8 * 3600)
        old.pausedSeconds = 120
        engine.start(old)
        XCTAssertNil(engine.session)
        let ended = try XCTUnwrap(saved.last)
        XCTAssertEqual(ended.end, old.start.addingTimeInterval(27 * 60))
        XCTAssertEqual(TimeCredit.workSeconds(ended), 25 * 60)
        let next = session()
        engine.start(next)
        defer { engine.cancel() }
        XCTAssertEqual(engine.session?.id, next.id)
        XCTAssertFalse(engine.isPaused)
        XCTAssertGreaterThan(engine.remaining, 24 * 60)
    }
}

extension FocusEngineStateTests {
    func testUnconfirmedSessionAloneSurvivesASecondRestart() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("focus-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var timer = FocusSession(title: "Write", start: now.addingTimeInterval(-900), plannedMinutes: 25)
        timer.updatedAt = now.addingTimeInterval(-300)
        let first = DataStore(fileURL: url, buildTag: nil)
        first.mutate(undoable: false) { $0.sessions = [timer] }
        first.saveNow()
        let recovered = DataStore(fileURL: url, buildTag: nil)
        recovered.mutate(undoable: false) { d in
            XCTAssertEqual(FocusEngine.holdInterrupted(&d, live: nil, now: now), 1)
        }
        recovered.updateSettings { $0.userName = "Robin" }
        recovered.saveNow()
        let reopened = DataStore(fileURL: url, buildTag: nil)
        XCTAssertTrue(reopened.sessions.isEmpty)
        XCTAssertEqual(reopened.data.interruptedSessions?.first?.id, timer.id)
        XCTAssertEqual(reopened.settings.userName, "Robin")
    }
}

extension FocusOrphanTests {
    func testInterruptedTimerCannotEndBeforeItStartedWhenClockGoesBack() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var data = AppData()
        data.sessions = [FocusSession(title: "Read", start: start, plannedMinutes: 25, now: start)]
        XCTAssertEqual(FocusEngine.holdInterrupted(&data, live: nil, now: start.addingTimeInterval(-3600)), 1)
        let held = try XCTUnwrap(data.interruptedSessions?.first)
        XCTAssertEqual(held.end, start)
        XCTAssertEqual(TimeCredit.workSeconds(held), 0)
    }
}
