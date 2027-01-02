import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

/// `--share-cards <dir>`: the Focus Clock and Season Climb posters, the sharing panel and the overview sheets, from
/// invented people. Never reads a planner.
@MainActor enum ShareCardsDemo {
  static let calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    c.firstWeekday = 2
    return c
  }()
  static let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 12))!

  // MARK: Invented people

  /// `days` of focus. `hours` is the minutes a typical day has in each hour; some days are shorter so the petals vary.
  static func clock(days: Int, _ hours: [Int: Double]) -> BearClock {
    var sessions = [FocusSession]()
    for d in 0..<days {
      let day = calendar.date(byAdding: .day, value: -d - 1, to: calendar.startOfDay(for: now))!
      for (hour, minutes) in hours.sorted(by: { $0.key < $1.key }) {
        let length = minutes * (0.7 + 0.3 * Double((d * 7 + hour * 5) % 4) / 3)
        var s = FocusSession(title: "Sample", start: calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!, plannedMinutes: 25)
        s.end = s.start.addingTimeInterval(length * 60)
        sessions.append(s)
      }
    }
    return BearClock(sessions: sessions, through: now, calendar: calendar)
  }
  static let dawn = clock(days: 24, [4: 6, 5: 38, 6: 56, 7: 50, 8: 30, 9: 16, 10: 8, 12: 5, 15: 9, 16: 14, 20: 5])
  static let day = clock(days: 30, [8: 14, 9: 40, 10: 55, 11: 52, 12: 24, 13: 34, 14: 46, 15: 33, 16: 18, 17: 7, 20: 9])
  static let dusk = clock(days: 18, [7: 9, 11: 7, 13: 10, 14: 13, 15: 20, 16: 28, 17: 45, 18: 57, 19: 53, 20: 36, 21: 12])
  static let night = clock(days: 40, [0: 47, 1: 30, 2: 11, 10: 8, 11: 14, 14: 10, 16: 6, 19: 12, 20: 21, 21: 40, 22: 57, 23: 58])
  static let first = clock(days: 4, [8: 25, 9: 45, 11: 12, 14: 30, 15: 20, 19: 34, 21: 10])

  /// Goals as (name, colour, days on which each milestone was finished; nil = still open).
  static func climb(weeks: Int, day today: Int, palette: UInt8, _ goals: [(String, Int, [Int?])]) -> SeasonClimb {
    let start = calendar.date(from: DateComponents(year: 2026, month: 8, day: 3))!
    func date(_ day: Int) -> Date { calendar.date(byAdding: .day, value: day, to: start)!.addingTimeInterval(43_200) }
    let season = Season(id: UUID(uuid: (palette, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), title: "Season 1", start: start, end: calendar.date(byAdding: .day, value: weeks * 7, to: start)!)
    var list = [Goal](), milestones = [Milestone]()
    for (title, colour, days) in goals {
      let goal = Goal(seasonId: season.id, title: title, colorIndex: colour)
      list.append(goal)
      for (i, day) in days.enumerated() {
        var m = Milestone(goalId: goal.id, title: "Sample", order: i)
        if let day { m.isDone = true; m.completedAt = date(day) }
        milestones.append(m)
      }
    }
    return SeasonClimb(season: season, goals: list, milestones: milestones, now: date(today), calendar: calendar)!
  }
  static let names = ["Play one song on piano", "Run a 10k", "Launch the shop"]
  static let baseCamp = climb(weeks: 12, day: 2, palette: 3, [(names[0], 4, [nil, nil]), (names[1], 1, [nil, nil, nil]), (names[2], 0, [nil, nil])])
  static let middle = climb(weeks: 12, day: 46, palette: 0, [(names[0], 4, [8, 33, nil]), (names[1], 1, [15, 40, nil, nil]), (names[2], 0, [20, nil])])
  static let finished = climb(weeks: 12, day: 90, palette: 1, [(names[0], 4, [9, 36, 71]), (names[1], 1, [16, 44, 66, 80]), (names[2], 0, [23, 58, 79])])
  /// One goal, half a year, a long wait and then a rush.
  static let other = climb(weeks: 26, day: 150, palette: 2, [("Write the book", 3, [96, 124, 138, 138, 147, nil])])
  static let manyFlags = climb(weeks: 12, day: 90, palette: 2, (0..<5).map { g in ("Goal \(g + 1)", g, (0..<6).map { $0 == 5 && g > 2 ? nil : 6 + g * 3 + $0 * 13 }) })
  static let oneDay = climb(weeks: 12, day: 9, palette: 1, [("Move house", 2, [8, 8, 8, 8, 8, nil]), ("Learn to swim", 5, [nil, nil])])
  static let thin = climb(weeks: 12, day: 90, palette: 0, [("Learn Spanish", 6, [50, nil, nil, nil]), ("Sleep by eleven", 3, [nil, nil])])

  static let early = climb(weeks: 12, day: 50, palette: 3, [("Learn to sail", 0, [10, 24, 49]), ("Sell the car", 2, [30])])

  static let none = climb(weeks: 12, day: 90, palette: 1, [("Learn chess", 0, [nil, nil])])
  static let nearTop = climb(weeks: 6, day: 38, palette: 2, [("A goal with a rather long name that runs on", 0, [3, 9, 20, 30]), ("Two", 1, [5, 28]), ("Three", 3, [36, nil]), ("Four", 4, [12]), ("Five", 5, [21])])

  // MARK: Output

  static func write(to dir: URL) throws {
    TimeFormat.styleOverride = .twelve
    DS.motionEnabled = false
    AppClock.override = now
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func save(_ name: String, _ image: CGImage?) throws {
      guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
      try png.write(to: dir.appendingPathComponent(name + ".png"))
    }
    func sheet<V: View>(_ name: String, scale: CGFloat = 1, _ view: V) throws {
      let renderer = ImageRenderer(content: view)
      renderer.scale = scale
      try save(name, renderer.cgImage)
    }
    func row(_ cards: [ShareCard], _ format: ShareFormat, width: CGFloat) -> some View {
      HStack(spacing: 28) {
        ForEach(cards.indices, id: \.self) {
          ShareCardView(card: cards[$0], format: format).frame(width: width).clipShape(RoundedRectangle(cornerRadius: 20))
        }
      }
      .padding(36).background(Color(hex: 0xECECEF))
    }
    let clocks: [ShareCard] = [dawn, day, dusk, night, first].map { .clock($0) }
    let climbs: [ShareCard] = [baseCamp, middle, finished, other].map { .climb($0) }
    try sheet("focus-clock-overview", row(clocks, .story, width: 432))
    try sheet("season-climb-overview", row(climbs, .story, width: 432))
    if CommandLine.arguments.contains("--edges") {
      try sheet("edges-story", row([manyFlags, oneDay, thin, early].map { .climb($0) }, .story, width: 432))
      try sheet("edges-names", HStack(alignment: .top, spacing: 28) {
        ShareCardView(card: .climb(nearTop), format: .story, showNames: true).frame(width: 432)
        ShareCardView(card: .climb(finished), format: .story, showNames: true).frame(width: 432)
        ShareCardView(card: .climb(nearTop), format: .square, showNames: true).frame(width: 432)
        ShareCardView(card: .climb(baseCamp), format: .square, showNames: true).frame(width: 432)
        ShareCardView(card: .climb(none), format: .story).frame(width: 432)
      }.padding(36))
      try sheet("edges-square", row([.clock(dawn), .clock(first)] + climbs, .square, width: 432))
      try sheet("stickers", row(clocks + climbs, .sticker, width: 360))
    }
    for (name, card) in [("focus-clock-night", ShareCard.clock(night)), ("season-climb-finished", .climb(finished))] {
      for format in [ShareFormat.story, .square, .sticker] {
        guard let png = ShareRender.png(card, format) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: dir.appendingPathComponent("\(name)-\(format == .sticker ? "transparent" : format.rawValue.lowercased()).png"))
      }
    }
    try sheet("thumbnails", scale: 2, thumbnails)
    try panels(save)
    for (name, view) in try inPlace() { try save(name, view) }
  }

  /// Both cards at 120 px in a feed-like row, then the transparent ones over a plain drawn "photo".
  private static var thumbnails: some View {
    VStack(alignment: .leading, spacing: 24) {
      HStack(spacing: 10) {
        ForEach(Array([ShareCard.clock(dawn), .clock(day), .clock(dusk), .clock(night), .clock(first), .climb(baseCamp), .climb(middle), .climb(finished), .climb(other)].enumerated()), id: \.offset) {
          ShareCardView(card: $0.element, format: .square).frame(width: 120, height: 120)
        }
      }
      HStack(spacing: 24) {
        ForEach(Array([ShareCard.clock(night), .climb(finished), .clock(dusk)].enumerated()), id: \.offset) { i, card in
          ZStack {
            photo(i)
            ShareCardView(card: card, format: .sticker).frame(width: 330).offset(y: 20)
          }
          .frame(width: 370, height: 480).clipShape(RoundedRectangle(cornerRadius: 16))
        }
      }
    }
    .padding(24).background(Color.white)
  }

  /// Stands in for someone's photo: a dark desk by a window, a beach, a park.
  private static func photo(_ i: Int) -> some View {
    let (top, bottom, floor): (UInt32, UInt32, UInt32) = [(0x3B3A40, 0x6B5A4E, 0x2A2220), (0x8FC1D9, 0xDCE9E6, 0xD9C7A0), (0xC9D8E4, 0x9DB58B, 0x55704A)][i]
    return ZStack(alignment: .bottom) {
      LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom)
      Circle().fill(.white.opacity(0.25)).frame(width: 200).blur(radius: 30).offset(x: -90, y: -260)
      Rectangle().fill(Color(hex: floor)).frame(height: 150).blur(radius: 3)
    }
  }

  // MARK: Panel

  private static func host<V: View>(_ view: V, dark: Bool, size: CGSize) -> CGImage? {
    let root = NSHostingView(rootView: view.doBearAppearance().environment(\.colorScheme, dark ? .dark : .light)
      .frame(width: size.width, height: size.height).background(Theme.surface).transaction { $0.disablesAnimations = true })
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = root
    root.frame = CGRect(origin: .zero, size: size)
    window.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    root.layoutSubtreeIfNeeded()
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    rep.size = size
    root.cacheDisplay(in: root.bounds, to: rep)
    return rep.cgImage
  }

  private static func panels(_ save: (String, CGImage?) throws -> Void) throws {
    let size = CGSize(width: 680, height: 580)
    let shots = [(ShareCard.clock(night), ShareFormat.story), (.climb(finished), .square), (.climb(middle), .story), (.clock(first), .sticker)]
    var images = [CGImage]()
    for dark in [false, true] {
      for (card, format) in shots.prefix(CommandLine.arguments.contains("--edges") ? 4 : 2) {
        if let image = host(SharePanel(card: card, format: format), dark: dark, size: size) { images.append(image) }
      }
    }
    let columns = images.count / 2
    let renderer = ImageRenderer(content: Grid(horizontalSpacing: 28, verticalSpacing: 28) {
      ForEach(0..<2, id: \.self) { row in
        GridRow {
          ForEach(0..<columns, id: \.self) { column in
            Image(decorative: images[row * columns + column], scale: 2).clipShape(RoundedRectangle(cornerRadius: 14))
          }
        }
      }
    }.padding(32).background(Color(hex: 0x9A9AA3)))
    renderer.scale = 1.5
    try save("sharing-panel", renderer.cgImage)
  }

  /// Where the Share buttons sit, drawn from a scratch planner: Insights and the season recap.
  private static func inPlace() throws -> [(String, CGImage?)] {
    guard CommandLine.arguments.contains("--in-place") else { return [] }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let env = AppEnvironment(store: DataStore(fileURL: scratch.appendingPathComponent("demo.json")))
    env.calendarService = nil
    env.remindersService = nil
    AppClock.override = nil
    Snapshots.seed(env)
    func shot<V: View>(_ view: V, _ size: CGSize) -> CGImage? {
      host(view.environmentObject(env).environmentObject(env.store), dark: false, size: size)
    }
    return [("in-place-insights", shot(InsightsView().frame(height: 2600), CGSize(width: 1100, height: 2600))),
            ("in-place-recap", shot(RecapStory(), CGSize(width: 980, height: 700)))]
  }
}
