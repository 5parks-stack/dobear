import XCTest
@testable import DoBearCore

/// Owner bug (26 Nov 2026): Replan → Review → Keep showed the plan, then "went back to the previous one".
/// `AppEnvironment.accept` checked the plan against events from *every* calendar (hidden ones too) and threw the
/// whole plan away on the first clash. These cover the per-op check that replaced it.
@MainActor final class ChangeSetAcceptanceTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
    func block(_ title: String, _ a: Double, _ b: Double, kind: BlockKind = .task) -> Block {
        Block(title: title, kind: kind, start: at(a), end: at(b), now: t0)
    }
    func move(_ b: Block, to a: Double) -> ChangeOp {
        var after = b; after.start = at(a); after.end = at(a).addingTimeInterval(b.duration)
        return ChangeOp(kind: .move, before: b, after: after, reason: "Rescheduled a missed block")
    }
    func event(_ a: Double, _ b: Double, calendar: String = "cal") -> ExternalEvent {
        ExternalEvent(id: UUID().uuidString, calendarId: calendar, calendarTitle: "", title: "Class", start: at(a), end: at(b),
                      isAllDay: false, isPrivate: false)
    }

    func testMirrorBookkeepingDoesNotMakeAnOpStale() {
        let b = block("Garden", 0, 60)
        let op = move(b, to: 120)
        var live = b; live.calendarEventId = "EK:1"; live.updatedAt = at(5)   // the calendar mirror wrote back after propose
        let r = ChangeSetAcceptance.evaluate([op], source: .rule, blocks: [live], events: [])
        XCTAssertEqual(r.acceptedIds, [op.id]); XCTAssertNil(r.notice)
    }

    func testChangedBlockIsSkippedOthersApply() {
        let a = block("A", 0, 30), b = block("B", 40, 70)
        let opA = move(a, to: 200), opB = move(b, to: 300)
        var draggedB = b; draggedB.start = at(45); draggedB.end = at(75)
        let r = ChangeSetAcceptance.evaluate([opA, opB], source: .rule, blocks: [a, draggedB], events: [])
        XCTAssertEqual(r.acceptedIds, [opA.id])
        XCTAssertEqual(r.notice, "1 change skipped: blocks changed")
    }

    func testOccupiedSlotSkipsOnlyThatOp() {
        let a = block("A", 0, 30), b = block("B", 40, 70)
        let opA = move(a, to: 200), opB = move(b, to: 300)
        let r = ChangeSetAcceptance.evaluate([opA, opB], source: .rule, blocks: [a, b], events: [event(310, 320)])
        XCTAssertEqual(r.acceptedIds, [opA.id])
        XCTAssertEqual(r.notice, "1 change skipped: time taken")
        // A hidden calendar's event is not passed in (the planner never saw it), so nothing is skipped.
        XCTAssertEqual(ChangeSetAcceptance.evaluate([opA, opB], source: .rule, blocks: [a, b], events: []).acceptedIds, [opA.id, opB.id])
    }

    func testProtectedWindowIsAContainerNotAConflict() {
        let window = block("Deep work", 100, 300, kind: .protected), a = block("A", 0, 60)
        let r = ChangeSetAcceptance.evaluate([move(a, to: 120)], source: .rule, blocks: [window, a], events: [])
        XCTAssertEqual(r.accepted.count, 1)
    }

    func testOpIntoSlotOfAnUnselectedMoveIsSkipped() {
        // Garden leaves 16:00; Music moves into it. Ticking only Music leaves Garden where it is.
        let garden = block("Garden", 100, 220), music = block("Music", 0, 120)
        let opQ = move(garden, to: 400), opP = move(music, to: 110)
        XCTAssertEqual(ChangeSetAcceptance.evaluate([opQ, opP], source: .rule, blocks: [garden, music], events: []).accepted.count, 2)
        let only = ChangeSetAcceptance.evaluate([opP], source: .rule, blocks: [garden, music], events: [])
        XCTAssertTrue(only.accepted.isEmpty); XCTAssertEqual(only.skipped.first?.reason, .occupied)
    }

    func testApplyOnlyTicked() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("accept-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        let a = block("A", 0, 30), b = block("B", 40, 70)
        store.mutate { $0.blocks = [a, b] }
        let opA = move(a, to: 200), opB = move(b, to: 300)
        let cs = ChangeSet(source: .rule, title: "Replan", ops: [opA, opB])
        store.propose(cs)
        // Review opened, nothing ticked: Keep is disabled, and an empty selection applies nothing.
        store.apply(store.pendingChangeSet!, only: [])
        XCTAssertEqual(store.block(a.id)?.start, at(0)); XCTAssertEqual(store.block(b.id)?.start, at(40))
        store.propose(cs)
        store.apply(store.pendingChangeSet!, only: [opB.id])
        XCTAssertEqual(store.block(a.id)?.start, at(0))
        XCTAssertEqual(store.block(b.id)?.start, at(300))
        XCTAssertNil(store.pendingChangeSet)
        XCTAssertEqual(store.data.appliedSuggestions?.count, 1, "an empty selection records nothing")
    }

    /// "The fix will take 30 minutes longer", right up to the next event: Coach offered it, so Keep takes it.
    func testCoachMayUseTheGapBeforeAnEvent() {
        let a = block("A", 0, 30), op = move(a, to: 120), end = 150.0
        var data = AppData()
        data.settings.planner.bufferMinutes = 10
        func kept(_ source: ChangeSource, _ from: Double) -> Bool {
            !ChangeSetAcceptance.evaluate([op], source: source, blocks: [a], events: [event(from, from + 60)], data: data).accepted.isEmpty
        }
        XCTAssertTrue(kept(.ai, end))
        XCTAssertFalse(kept(.ai, end - 5), "a real overlap")
        XCTAssertFalse(kept(.rule, end), "Replan keeps its gap")
    }
}

extension ChangeSetAcceptanceTests {
    func testDeclinedAndCancelledOccurrencesFreeTheSlotAtKeep() {
        let b = block("Plan", 0, 30)
        let op = move(b, to: 120)
        let p = PlannerPreferences()
        for allDay in [false, true] {
            var clash = event(120, 150)
            clash.isAllDay = allDay
            clash.busyAllDay = allDay
            clash.available = false
            clash.declinedOrCancelled = true
            XCTAssertNil(p.planningEvent(clash))
            XCTAssertEqual(ChangeSetAcceptance.evaluate([op], source: .rule, blocks: [b], events: [clash]).acceptedIds, [op.id])
            var other = clash
            other.id += "/next"
            other.declinedOrCancelled = false
            XCTAssertNotNil(p.planningEvent(other))
            XCTAssertTrue(ChangeSetAcceptance.evaluate([op], source: .rule, blocks: [b], events: [clash, other]).acceptedIds.isEmpty)
        }
    }
}
