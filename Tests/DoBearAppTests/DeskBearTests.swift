import XCTest
@testable import DoBear
@testable import DoBearCore

@MainActor final class DeskBearTests: XCTestCase {
  private func go(_ s: inout DeskSim, _ seconds: Double) -> [DeskEvent] {
    var seen: [DeskEvent] = []
    for _ in 0..<Int(seconds * 60) { s.step(1 / 60); seen += s.events; s.events = [] }
    return seen
  }

  func testBringsTheFileInTimeOnAnyScreen() {
    for width in [900.0, 1512, 3440, 5120] as [CGFloat] {
      var s = DeskSim(width: width)
      s.startFocus(withFile: true)
      XCTAssertEqual(go(&s, 8.5), [.openFile], "\(width)")
      _ = go(&s, 5)
      XCTAssertEqual(s.act, .work)
      XCTAssertEqual(s.x, s.spot, accuracy: 1)
    }
  }

  /// From the start of a session until the timer drops into the bear, not counting the drop itself.
  func testSoonReadyForTheTimerAndSittingStillByThen() {
    for width in [900.0, 1280, 1512, 1920, 2560, 3440] as [CGFloat] {
      var s = DeskSim(width: width)
      s.startFocus(withFile: true)
      var time = 0.0
      while !s.readyForTimer, time < 20 { s.step(1 / 60); time += 1 / 60 }
      XCTAssertLessThan(time, 7.2, "\(width)")
      XCTAssertGreaterThan(s.pose.sit, 0.9, "\(width)")
      XCTAssertEqual(s.x, s.spot, accuracy: 1)
    }
  }

  func testCrosserEachTimeThenBackToWork() {
    var s = DeskSim(width: 1512)
    s.startFocus(withFile: false); _ = go(&s, 15)
    var moods: [DeskAct] = []
    for _ in 0..<4 { s.blocked(); _ = go(&s, 1); moods.append(s.act) }
    XCTAssertEqual(moods, [.angry(1), .angry(2), .angry(3), .angry(3)])
    _ = go(&s, 5)
    XCTAssertEqual(s.act, .work)
    s.breakTime(); s.blocked(); _ = go(&s, 3)
    XCTAssertEqual(s.act, .nap, "blocking is off duty on a break")
    s.resume(); _ = go(&s, 1)
    XCTAssertEqual(s.act, .work)
  }

  func testEveryEndingLeavesTheScreen() {
    for early in [true, false] {
      var s = DeskSim(width: 1512)
      s.startFocus(withFile: true); _ = go(&s, 2)
      early ? s.leave() : s.finish()
      XCTAssertEqual(go(&s, 25).last, .left)
      XCTAssertFalse(s.visible)
    }
  }

  func testTakingTheTimerIsOverBeforeItRests() {
    var s = DeskSim(width: 1512)
    s.startFocus(withFile: false); _ = go(&s, 90)
    XCTAssertTrue(s.resting)
    s.gulp()
    XCTAssertFalse(s.resting)
    while !s.resting { s.step(1 / 60) }
    XCTAssertEqual(s.pose.squash, 0, accuracy: 0.002)
    s.wakeToBlink()
    while !s.resting { s.step(1 / 60) }
    XCTAssertGreaterThan(s.pose.eyes, 0.8, "never left with its eyes half shut")
  }

  func testOldSettingsOpenWithTheBearOnAndItSwitchesOff() throws {
    let old = try JSONEncoder().encode(FocusPreferences())
    var prefs = try JSONDecoder().decode(FocusPreferences.self, from: old)
    XCTAssertNil(prefs.desktopBear)
    XCTAssertTrue(prefs.showsBear && prefs.bearTakesTimer)
    prefs.bearHoldsTimer = false
    XCTAssertFalse(prefs.bearTakesTimer)
    prefs.bearHoldsTimer = nil; prefs.desktopBear = false; prefs.bearSize = .large
    let back = try JSONDecoder().decode(FocusPreferences.self, from: JSONEncoder().encode(prefs))
    XCTAssertFalse(back.showsBear || back.bearTakesTimer)
    XCTAssertEqual(back.bearSize, .large)
  }

  /// Everything that can happen, in every order: the bear always settles or leaves, on screen and at rest.
  func testNoOrderOfEventsLeavesItStuck() {
    var seed: UInt64 = 7
    func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    for size in [20, 26, 34] as [CGFloat] {
      for round in 0..<150 {
        var s = DeskSim(width: [900, 1512, 3440][roll(3)])
        s.r = size
        s.startFocus(withFile: roll(2) == 0)
        var last = s.x
        for _ in 0..<12 {
          switch roll(8) {
          case 0: s.blocked()
          case 1: s.breakTime()
          case 2: s.resume()
          case 3: s.poke()
          case 4: s.gulp()
          case 5: s.pickUp(); s.hand = CGPoint(x: CGFloat(roll(900)), y: CGFloat(roll(600))); _ = go(&s, 0.5); s.letGo(vx: CGFloat(roll(1800) - 900), vy: CGFloat(roll(1600) - 900)); last = s.x
          case 6: s.startFocus(withFile: roll(2) == 0)
          default: break
          }
          for _ in 0..<roll(240) {
            s.step(1 / 60)
            XCTAssertTrue(s.x.isFinite && s.y.isFinite && s.y >= 0 && s.pose.squash.isFinite)
            XCTAssertLessThan(abs(s.x - last), 32, "jumped in round \(round)")
            last = s.x
          }
          s.events = []
        }
        s.resume()
        var wait = 0
        while !(s.resting && s.act == .work), wait < 6000 { s.step(1 / 60); wait += 1 }
        XCTAssertTrue(s.resting && s.act == .work, "round \(round): \(s.act)")
        XCTAssertTrue((size...(s.width - size)).contains(s.x), "round \(round): \(s.x)")
        s.finish()
        XCTAssertEqual(go(&s, 60).last, .left)
      }
    }
  }
}

extension DeskBearTests {
  func testLargeBearDoesNotJumpWhenReleasedAtScreenEdges() {
    for edge: CGFloat in [0, 900] {
      var sim = DeskSim(width: 900)
      sim.r = 34
      sim.startFocus(withFile: false)
      sim.pickUp()
      sim.hand = CGPoint(x: edge, y: 120)
      _ = go(&sim, 0.5)
      let held = sim.x
      sim.letGo(vx: edge == 0 ? -300 : 300, vy: 0)
      sim.step(1 / 60)
      XCTAssertLessThan(abs(sim.x - held), 32)
    }
  }
}
