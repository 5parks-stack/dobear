import AppKit
@testable import DoBearAI
import DoBearCore
import SwiftUI
import XCTest

@testable import DoBear

/// Presses every switch in every Settings pane, on and off, in a real window with invented data.
@MainActor final class SettingsSwitchTests: XCTestCase {
  /// Centres of the 16-point white knobs, top to bottom, in window points. Nothing else in Settings is a white disc that size.
  private func knobs(_ host: NSView) -> [CGPoint] {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width), pixelsHigh: Int(host.bounds.height), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
    rep.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let data = rep.bitmapData else { return [] }
    let w = rep.pixelsWide, h = rep.pixelsHigh, row = rep.bytesPerRow
    func white(_ x: Int, _ y: Int) -> Bool {
      guard x >= 0, y >= 0, x < w, y < h else { return false }
      let p = data + y * row + x * 4
      return p[0] > 250 && p[1] > 250 && p[2] > 250
    }
    let near = [(0, 0), (6, 0), (-6, 0), (0, 6), (0, -6), (4, 4), (-4, 4), (4, -4), (-4, -4)], far = [(11, 0), (-11, 0), (0, 11), (0, -11)]
    var out: [CGPoint] = []
    for y in 12..<(h - 12) {
      for x in 212..<(w - 12) where white(x, y) && near.allSatisfy({ white(x + $0.0, y + $0.1) }) && far.allSatisfy({ !white(x + $0.0, y + $0.1) }) {
        if !out.contains(where: { abs($0.x - CGFloat(x)) < 14 && abs($0.y - CGFloat(y)) < 14 }) { out.append(CGPoint(x: x, y: y)) }
      }
    }
    return out.sorted { ($0.y.rounded(), $0.x) < ($1.y.rounded(), $1.x) }
  }
  private func click(_ p: CGPoint, _ window: NSWindow) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      if let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: window.contentView!.bounds.height - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) { window.sendEvent(e) }
    }
    settle()
  }
  private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.12)) }

  func testEverySwitchSavesOnAndOff() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-switch-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)), store = env.store
    env.calendarService = nil; env.remindersService = nil
    env.calendars = [CalendarInfo(id: "a", title: "Work", sourceTitle: "iCloud", colorHex: "#5856D6", isWritable: true),
                     CalendarInfo(id: "b", title: "Home", sourceTitle: "iCloud", colorHex: "#5856D6", isWritable: true)]
    store.mutate(undoable: false) { $0.goals = [Goal(title: "Learn Spanish")]; $0.settings.ai.enabled = true; $0.settings.ai.providerChosen = true }
    let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    let defaults = UserDefaults.standard, before = defaults.persistentDomain(forName: domain) ?? [:]
    defer { defaults.setPersistentDomain(before, forName: domain); try? FileManager.default.removeItem(at: folder) }
    func state() throws -> String {
      let coder = JSONEncoder(); coder.outputFormatting = .sortedKeys
      let saved = String(decoding: try coder.encode(store.settings), as: UTF8.self)
      let proactive = String(decoding: try coder.encode(CoachProactive.shared.settings), as: UTF8.self)
      let own = (defaults.persistentDomain(forName: domain) ?? [:]).filter { !$0.key.hasPrefix("NS") }
      return saved + proactive + own.keys.sorted().map { "\($0)=\(own[$0]!)" }.joined(separator: ";")
    }
    _ = NSApplication.shared
    var pressed: [String: Int] = [:]
    for pane in ["General", "Calendars", "Reminders", "Focus & blocking", "Coach", "Sync"] {
      let host = NSHostingView(rootView: SettingsView(pane: pane).environmentObject(env).environmentObject(store))
      let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 3000), styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false; window.contentView = host
      window.appearance = NSAppearance(named: .darkAqua)
      window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
      window.orderBack(nil)
      host.layoutSubtreeIfNeeded(); settle()
      let found = knobs(host).count
      for i in 0..<found {
        let all = knobs(host)
        guard all.indices.contains(i) else { XCTFail("\(pane) \(i + 1) went"); continue }
        // These ask macOS itself (Login Items, Notes), so a test must not press them.
        if pane == "General" && i == 1 || pane == "Sync" { continue }
        let start = try state()
        click(all[i], window)
        let on = try state()
        XCTAssertNotEqual(on, start, "\(pane) switch \(i + 1) at \(all[i]) saves nothing")
        // The knob has moved to the other end; the row may have opened more rows below it.
        guard let back = knobs(host).first(where: { abs($0.y - all[i].y) < 4 && abs($0.x - all[i].x) < 20 }) else { XCTFail("\(pane) \(i + 1) can’t be turned back"); continue }
        click(back, window)
        XCTAssertNotEqual(try state(), on, "\(pane) switch \(i + 1) doesn’t switch back")
        pressed[pane, default: 0] += 1
      }
      print("SWITCHES \(pane): \(found) found, \(pressed[pane] ?? 0) pressed")
      window.contentView = nil; window.close()
    }
    XCTAssertGreaterThan(pressed.values.reduce(0, +), 25, "\(pressed)")
  }

  func testWeekStartAndRemindersOutsideWorkTakeEffect() {
    let defaults = UserDefaults.standard, old = defaults.object(forKey: AppCalendar.weekStartKey)
    defer { defaults.set(old, forKey: AppCalendar.weekStartKey) }
    defaults.set(1, forKey: AppCalendar.weekStartKey); XCTAssertEqual(AppCalendar.current.firstWeekday, 1)
    defaults.set(0, forKey: AppCalendar.weekStartKey); XCTAssertEqual(AppCalendar.current.firstWeekday, 2)

    let cal = AppCalendar.current, night = cal.date(bySettingHour: 23, minute: 0, second: 0, of: Date())!
    var prefs = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 540, endMinute: 1020))
    let nudge = Nudge(id: "x", kind: .missedBlock, title: "Missed", detail: "", actions: [], fact: CoachFact(text: "", plainText: ""), blockID: nil, taskID: nil, goalID: nil, weight: 1)
    var quiet = NudgeLedger(), loud = NudgeLedger()
    XCTAssertTrue(quiet.batches([nudge], preferences: prefs, now: night, calendar: cal).isEmpty)
    prefs.remindersOutsideWork = true
    XCTAssertEqual(loud.batches([nudge], preferences: prefs, now: night, calendar: cal).count, 1)
  }
}

extension SettingsSwitchTests {
  func testPastEventsDefaultRestoreAndSearch() throws {
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    var prefs = PlannerPreferences()
    XCTAssertFalse(prefs.leavePastEventsAlone)
    let legacy = try encoder.encode(prefs)
    XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("savedLeavePastEventsAlone"))
    XCTAssertFalse(try decoder.decode(PlannerPreferences.self, from: legacy).leavePastEventsAlone)
    prefs.leavePastEventsAlone = true
    XCTAssertTrue(try decoder.decode(PlannerPreferences.self, from: encoder.encode(prefs)).leavePastEventsAlone)
    XCTAssertTrue(SettingsSearch.matches("flights").contains { $0.title == "Leave past events alone" && $0.pane == "General" })
  }
}
