import AppKit
import DoBearAI
import DoBearCore
import SwiftUI

/// `--manifesto`: the season letter page, its edit state, the AI-off fallback and the Goals card, in light and dark,
/// using Luke's invented exam season (a scratch store). Writes snapshots/manifesto/.
@MainActor
enum ManifestoDemo {
  static let courses = ["Cloud basics", "Networking", "Security", "Databases", "Cost and scaling"]
  static let letter = Manifesto(title: DemoWorkspace.letterTitle, body: DemoWorkspace.letter).with(lead: DemoWorkspace.letterLead)

  static func seed(_ env: AppEnvironment, manifesto: Manifesto) {
    let cal = Calendar(identifier: .gregorian)
    let today = cal.startOfDay(for: Date())
    func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today)! }
    AppClock.override = today.addingTimeInterval(10 * 3600)
    var m = manifesto
    m.signedName = DemoWorkspace.firstName
    m.signedAt = day(-2).addingTimeInterval(20 * 3600 + 30 * 60)
    let season = Season(title: "Season 1", start: day(-2), end: day(19), manifesto: m)
    env.store.mutate(undoable: false) { d in
      d.seasons = [season]
      d.goals = courses.enumerated().map { i, t in
        var g = Goal(seasonId: season.id, title: t, colorIndex: [0, 3, 2, 4, 1][i])
        g.why = "To run our servers myself"
        return g
      }
      d.habits = [Habit(title: "Gym", schedule: .timesPerWeek, timesPerWeek: 4)]
      d.tasks = []; d.blocks = []; d.milestones = []
    }
    env.selectedSeasonID = season.id
  }

  static func render(_ env: AppEnvironment, scheme: (String) -> Void,
                     _ render: (String, AnyView, CGSize) throws -> Void) throws {
    let dir = "manifesto/"
    for mode in ["light", "dark"] {
      scheme(mode)
      seed(env, manifesto: letter)
      for size in [CGSize(width: 1440, height: 900), CGSize(width: 1100, height: 720)] {
        let tag = "\(Int(size.width))x\(Int(size.height))"
        try render(dir + "page-" + tag, AnyView(framed(ManifestoView(container: size), size)), size)
      }
      var long = letter
      long.title = "This is the season I back myself early and enjoy finding out how far that goes."
      long.lead = nil
      long.body = String(repeating: "I like how the mornings feel now. I get up, I make a start, and by the second coffee I’ve forgotten that I was ever nervous about it.\n\n", count: 4)
      long.signedName = DemoWorkspace.firstName
      long.signedAt = AppClock.now
      let compact = CGSize(width: 1100, height: 720)
      try render(dir + "long-title", AnyView(framed(ManifestoView(container: compact, preview: long), compact)), compact)
      let tall = CGSize(width: 1440, height: 1500)
      try render(dir + "page-full", AnyView(framed(ManifestoView(container: tall), tall)), tall)
      try render(dir + "edit", AnyView(framed(ManifestoView(editing: true, container: CGSize(width: 1440, height: 900)), CGSize(width: 1440, height: 900))), CGSize(width: 1440, height: 900))
      // Signed by hand in setup: the drawing, never the word "Signed".
      let flow = OnboardingFlow(fixture: true)
      flow.journey.drawSignature = true
      flow.journey.strokes = [SignatureStroke(points: (0...60).flatMap { i -> [Double] in
        let t = Double(i) / 60
        return [0.06 + 0.42 * t, 0.5 - 0.32 * sin(t * 19) * (1 - 0.6 * t)]
      })]
      var drawn = ManifestoWriter.resolved(env.displayedSeason!.manifesto, data: env.store.data, seasonID: env.displayedSeason!.id)
      drawn.signedName = "Signed"
      drawn.signatureImage = flow.signatureImage()
      try render(dir + "card-drawn", AnyView(VStack(spacing: 24) {
        ManifestoCard(manifesto: drawn) {}
        SignedPaper(manifesto: drawn)
      }.frame(width: 340).padding(32).background(Theme.canvas)), CGSize(width: 404, height: 720))
      try render(dir + "card", AnyView(ManifestoCard(manifesto: env.displayedSeason!.manifesto) {}.frame(width: 340).padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)), CGSize(width: 404, height: 330))
      env.screen = .goals
      try render(dir + "goals", AnyView(RootView()), CGSize(width: 1360, height: 850))
      // AI off: the deterministic letter from the same goals.
      let fallback = ManifestoWriter.fallback(data: env.store.data, seasonID: env.displayedSeason?.id)
      seed(env, manifesto: fallback)
      try render(dir + "fallback-full", AnyView(framed(ManifestoView(container: tall), tall)), tall)
      try render(dir + "fallback-card", AnyView(ManifestoCard(manifesto: env.displayedSeason!.manifesto) {}.frame(width: 340).padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)), CGSize(width: 404, height: 330))
    }
  }

  private static func framed<V: View>(_ view: V, _ size: CGSize) -> some View {
    ZStack {
      Color.black.opacity(0.28)
      view.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
    }
    .frame(width: size.width, height: size.height)
  }
}
