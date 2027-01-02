import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// A planner file with one odd value in it (edited by hand, cut short, from another version) must open or be refused safely.
/// It must never crash DoBear, now or on the first plan. `DOBEAR_DAMAGE_RUNS` / `DOBEAR_DAMAGE_FIRST` choose the seeds.
@MainActor final class DamagedPlannerTests: XCTestCase {
  func testOneOddValueNeverCrashes() throws {
    let vars = ProcessInfo.processInfo.environment
    let runs = Int(vars["DOBEAR_DAMAGE_RUNS"] ?? "") ?? 60, first = Int(vars["DOBEAR_DAMAGE_FIRST"] ?? "") ?? 1
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-damage-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let seedStore = DataStore(fileURL: dir.appendingPathComponent("seed.json"), buildTag: nil)
    DemoWorkspace.seed(seedStore, now: Date())
    let whole = try JSONSerialization.jsonObject(with: seedStore.exportJSON())
    for n in first..<(first + runs) {
      let (broken, path) = Self.damaged(whole, seed: n)
      let url = dir.appendingPathComponent("s\(n).json")
      try JSONSerialization.data(withJSONObject: broken).write(to: url)
      if vars["DOBEAR_DAMAGE_SHOW"] != nil { print("DAMAGE \(n) \(path)"); fflush(stdout) }
      let store = DataStore(fileURL: url, buildTag: nil)
      if store.safeMode != nil { if vars["DOBEAR_DAMAGE_SHOW"] != nil { print("  refused") }; continue }
      let env = AppEnvironment(store: store); env.calendarService = nil; env.remindersService = nil
      env.replan(); env.planWeek(); _ = env.planDay()
      store.mutate { $0.tasks.append(TaskItem(title: "New")) }
      XCTAssertNoThrow(try store.exportJSON(), path)
      store.saveNow(); XCTAssertNil(store.saveProblem, path)
      XCTAssertNil(DataStore(fileURL: url, buildTag: nil).safeMode, "saved but can't be opened again: \(path)")
    }
  }
}

extension DamagedPlannerTests {
  /// `whole` with one value removed or made absurd, and which.
  static func damaged(_ whole: Any, seed n: Int) -> (Any, String) {
    let odd: [Any] = [NSNull(), -1, 0, 1e300, -1e18, 9_223_372_036_854_775_807 as Int64, "", "1970-01-01T00:00:00Z", "9999-12-31T23:59:59Z", "0001-01-01T00:00:00Z",
                      [Any](), [String: Any](), true, "\u{0}\u{202E}🐻", 0.0000001]
    let days = ["0001-01-01T00:00:00Z", "1970-01-01T00:00:00Z", "2026-12-31T23:59:59Z", "2027-02-28T18:30:00Z", "4001-01-01T00:00:00Z", "9999-12-31T23:59:59Z"]
    let numbers: [Any] = [-1, 0, 1, 7, 1441, 100_000, -2_147_483_648, 9_223_372_036_854_775_807 as Int64, -9_223_372_036_854_775_807 as Int64, 0.5]
    let words = ["", " ", "\u{0}\u{202E}🐻", String(repeating: "long ", count: 5000), "#"]
    var state = UInt64(n) &* 0x9E37_79B9_7F4A_7C15
    func roll(_ k: Int) -> Int { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Int(state % UInt64(max(1, k))) }
    var path = ""
    func damage(_ v: Any) -> Any {
      if let d = v as? [String: Any], !d.isEmpty {
        let k = d.keys.sorted()[roll(d.count)]; path += "/" + k; var out = d
        if roll(12) == 0 { out[k] = nil; path += " removed" } else { out[k] = damage(d[k]!) }
        return out
      }
      if let a = v as? [Any], !a.isEmpty { let i = roll(a.count); path += "[\(i)]"; var out = a; out[i] = damage(a[i]); return out }
      // Mostly the right kind of value, only absurd: the wrong kind is refused before it can do harm.
      var x = odd[roll(odd.count)]
      if roll(8) != 0 {
        if let t = v as? String { x = t.count == 20 && t.hasSuffix("Z") ? days[roll(days.count)] : t.count == 36 ? UUID().uuidString : words[roll(words.count)] }
        else if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { x = numbers[roll(numbers.count)] }
        else if v is NSNumber { x = roll(2) == 0 }
      }
      path += " = \(x)"; return x
    }
    return (damage(whole), path)
  }
}

extension DamagedPlannerTests {
  /// Calendars do hold events like this: a birthday from 1900, or one that "ends" in the year 4001.
  func testAnEventThatNeverEndsDoesNotFreezePlanning() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-long-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = DataStore(fileURL: dir.appendingPathComponent("s.json"), buildTag: nil)
    DemoWorkspace.seed(store, now: Date())
    let env = AppEnvironment(store: store); env.calendarService = nil; env.remindersService = nil
    let long = [(Date(timeIntervalSince1970: -2_208_988_800), Date.distantFuture, true), (Date().addingTimeInterval(-3600), Date.distantFuture, false),
                (Date(timeIntervalSince1970: 0), Date().addingTimeInterval(600), false)]
    for (n, e) in long.enumerated() {
      env.events = [ExternalEvent(id: "e\(n)", calendarId: "c", calendarTitle: "C", title: "Long", start: e.0, end: e.1, isAllDay: e.2, isPrivate: false)]
      let started = Date()
      env.replan(); env.planWeek(); _ = env.planDay()
      XCTAssertLessThan(Date().timeIntervalSince(started), 5, "event \(n)")
    }
  }
}
