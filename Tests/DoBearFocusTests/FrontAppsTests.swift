import DoBearCore
@testable import DoBearFocus
import XCTest

/// "Back to work" and the floating Start focus window both need to know where the person was.
final class FrontAppsTests: XCTestCase {
    private let bear: pid_t = 1, word: pid_t = 2, mail: pid_t = 3, game: pid_t = 4
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private func trail(_ pids: pid_t...) -> AppTrail {
        var t = AppTrail(own: bear)
        for (i, p) in pids.enumerated() { t.came(p, now: t0.addingTimeInterval(Double(i) * 60 - 6000)) }
        return t
    }

    func testGoesBackToTheAppBeforeTheBlockedOne() {
        XCTAssertEqual(trail(mail, word, game).last { $0 != game }, word)
        XCTAssertEqual(trail(word, mail, word, game).last { $0 != game }, word)
    }

    func testNeverGoesToDoBear() {
        XCTAssertEqual(trail(word, bear, game).last { $0 != game }, word, "the app before DoBear")
        XCTAssertNil(trail(bear, game).last { $0 != game }, "nothing left, so the Finder")
    }

    func testSkipsAppsThatHaveQuitOrAreBlockedToo() {
        XCTAssertEqual(trail(mail, word, game).last { $0 != game && $0 != word }, mail)
        XCTAssertNil(trail(word, game).last { $0 != game && $0 != word })
    }

    func testTheAppMacOSBringsForwardAfterHidingIsNotAChoice() {
        var t = trail(word, game)
        t.hid(now: t0)
        t.came(mail, now: t0.addingTimeInterval(0.2))
        XCTAssertEqual(t.last { $0 != game }, word)
        t.came(mail, now: t0.addingTimeInterval(5))
        XCTAssertEqual(t.last { $0 != game }, mail, "chosen by the person while the shield was up")
    }

    func testKnowsWhenANotificationJustBroughtDoBearForward() {
        var t = trail(word)
        t.came(bear, now: t0)
        XCTAssertTrue(t.justArrived(now: t0.addingTimeInterval(0.3)))
        XCTAssertFalse(t.justArrived(now: t0.addingTimeInterval(10)))
        t.came(bear, now: t0.addingTimeInterval(10))
        XCTAssertFalse(t.justArrived(now: t0.addingTimeInterval(10.1)), "it was in front already")
    }

    func testShieldStaysAwayWhileTheAppIsStillOpening() {
        let left = (id: "game", at: t0)
        XCTAssertTrue(AppBlocker.justLeft("game", leaving: left, now: t0.addingTimeInterval(1)))
        XCTAssertFalse(AppBlocker.justLeft("game", leaving: left, now: t0.addingTimeInterval(2)), "opened again: blocked again")
        XCTAssertFalse(AppBlocker.justLeft("chat", leaving: left, now: t0.addingTimeInterval(1)))
        XCTAssertFalse(AppBlocker.justLeft("game", leaving: nil, now: t0))
    }

    func testStartWindowFloatsUnlessDoBearIsInUse() {
        func place(_ cue: FocusStartCue, active: Bool, arrived: Bool = false, main: Bool = true) -> FocusStartPlace {
            .pick(cue, active: active, justArrived: arrived, mainWindowShowing: main)
        }
        for cue in [FocusStartCue.person, .notification, .automatic] {
            XCTAssertEqual(place(cue, active: true), .sheet)
            XCTAssertEqual(place(cue, active: false), .floating, "another app in front")
            XCTAssertEqual(place(cue, active: true, main: false), .floating, "main window closed")
        }
        XCTAssertEqual(place(.notification, active: true, arrived: true), .floating, "only the click brought DoBear forward")
        XCTAssertEqual(place(.person, active: true, arrived: true), .sheet, "clicked Focus in DoBear's window from another app")
    }
}
