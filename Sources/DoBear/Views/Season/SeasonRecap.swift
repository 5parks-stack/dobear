import SwiftUI
import DoBearCore
import DoBearPlanner

/// The recap as a large sheet. Round 8 fix: this used to wrap RecapStory in an NSHostingView that called
/// `enterFullScreenMode` from inside the sheet. That left shielding-level `_NSFullScreenWindow`s covering the
/// screen (two of them, never key) that outlived the sheet, so the app looked frozen until force-quit.
/// Regression check: `DoBearSnapshots --recap-probe <store.json> --fullscreen`.
struct SeasonRecapView: View {
    var body: some View {
        RecapStory().frame(minWidth: 900, idealWidth: 980, minHeight: 640, idealHeight: 700)
    }
}

struct RecapStory: View {
    @EnvironmentObject var env: AppEnvironment
    @EnvironmentObject var store: DataStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: Int
    init(page: Int = 0) { _page = State(initialValue: page) }
    @State private var newSeason = false
    private var seasons: [Season] { store.data.seasons.filter { !$0.isDeleted }.sorted { $0.start < $1.start } }
    private var number: Int { (seasons.firstIndex { $0.id == env.displayedSeason?.id } ?? 0) + 1 }
    /// The season's own name ("Season 2", "Spring term"); falls back to its position.
    private var seasonName: String {
        let title = env.displayedSeason?.title.trimmingCharacters(in: .whitespaces) ?? ""
        return title.isEmpty ? "Season \(number)" : title
    }
    private var nextSeasonName: String { Self.next(after: seasonName, number: number) }
    /// Continues the user's numbering when the title ends in a number ("Season 2" → "Season 3"), else by position.
    /// A year ("Autumn 2026") isn't a number to count on.
    static func next(after name: String, number: Int) -> String {
        let words = name.split(separator: " ")
        if words.count > 1, let last = words.last, let n = Int(last), (0..<1000).contains(n) {
            return words.dropLast().joined(separator: " ") + " \(n + 1)"
        }
        return "Season \(number + 1)"
    }

    var body: some View {
        ZStack {
            Theme.canvas
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 5) {
                    ForEach(0..<7) { i in
                        Button { go(i) } label: {
                            Capsule().fill(i <= page ? Theme.ink : Theme.surface3).frame(height: 3)
                                .padding(.vertical, 8)
                        }.buttonStyle(.plain).accessibilityLabel("Page \(i + 1)")
                    }
                    IconButton("xmark", label: "Close recap", size: 28, tint: Theme.muted) { env.sheet = nil }
                        .keyboardShortcut(.cancelAction)
                }
                HStack {
                    Text("\(seasonName) recap").font(Theme.Font.captionStrong).foregroundStyle(.secondary)
                    Spacer()
                    ShareClimbButton()
                }
                Spacer(minLength: 0)
                if let season = env.displayedSeason, let stats = env.recapStats() {
                    VStack(alignment: .leading, spacing: 22) {
                        switch page {
                        case 0:
                            HStack(alignment: .bottom, spacing: 18) {
                                MascotTile(pose: .proud, size: 66)
                                SeasonFocusProfile(weeks: stats.heatmap)
                            }
                            heading(season.title)
                            Text(TimeFormat.dateRange(season.start, season.lastDay))
                                .foregroundStyle(.secondary)
                        case 1:
                            heading("Focus by time of day")
                            FocusClock(stats: stats).frame(maxWidth: .infinity)
                        case 2:
                            heading(seasonName)
                            HStack(spacing: 40) {
                                CountStat(value: stats.focusedHours, unit: " h", label: "focused", delay: 0)
                                if Defaults.showFocusScore, let score = stats.averageScore {
                                    CountStat(value: score, unit: "", label: "average focus score", delay: 0.13)
                                }
                                CountStat(value: Double(stats.bestStreak), unit: "", label: "day streak, best", delay: 0.26)
                            }
                            MilestonesShelf(season: season)
                        case 3:
                            heading("Focus by day")
                            SeasonHeatmap(weeks: stats.heatmap)
                        case 4:
                            heading("Hours by goal")
                            let goals = store.data.goals.filter { !$0.isDeleted && $0.seasonId == season.id }
                            if goals.isEmpty { Text("No goals in this season.") }
                            ScrollView {
                                VStack(spacing: 16) {
                                    ForEach(goals) { goal in
                                        let hours = (stats.minutesByGoal[goal.id] ?? 0) / 60
                                        let progress = GoalProgress(goal: goal, env: env)
                                        VStack {
                                            HStack {
                                                Text(goal.title).bold()
                                                Spacer()
                                                // Per kind: result, time in range, attempts, shipped; hours and % for standard goals.
                                                Text(GoalKindRules.recapLine(
                                                    goal: goal, season: DateInterval(start: season.start, end: max(season.start, season.end)),
                                                    log: store.data.goalLogList, hours: hours, fraction: progress.fraction))
                                            }
                                            if let below = GoalKindRules.recapHoursBelow(goal: goal, hours: hours) {
                                                Text(below).font(Theme.Font.caption).frame(maxWidth: .infinity, alignment: .trailing)
                                            }
                                            ProgressView(value: max(0, stats.minutesByGoal[goal.id] ?? 0) / max(1, stats.minutesByGoal.values.max() ?? 0)).tint(Theme.goal(goal.colorIndex).solid)
                                        }
                                    }
                                }
                            }.frame(maxHeight: 280)
                        case 5:
                            if season.manifesto.isSigned {
                                SignedPaper(manifesto: season.manifesto).padding(24)
                                    .foregroundStyle(Color(hex: 0x443B30)).background(Color(hex: 0xFAF4E5), in: RoundedRectangle(cornerRadius: 12))
                                Button("Read the full season letter") { env.sheet = .manifesto }
                            } else { heading("No signed season letter") }
                        default:
                            heading("What’s next?")
                            Button("Plan \(nextSeasonName)") { newSeason = true }.controlSize(.large)
                        }
                    }.id(page).transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 12)))
                } else { heading("No season yet") }
                Spacer(minLength: 0)
                HStack {
                    Button("Back") { go(page - 1) }.keyboardShortcut(.leftArrow, modifiers: []).disabled(page == 0)
                    Spacer()
                    Text("\(page + 1) / 7").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button(page == 6 ? "Done" : "Next") {
                        if page == 6 {
                            env.sheet = nil
                            if let season = env.displayedSeason, season.end <= AppClock.now {
                                CompletionMoment.show("Season complete", key: "season-\(season.id)", big: true)
                            }
                        } else { go(page + 1) }
                    }.keyboardShortcut(.rightArrow, modifiers: [])
                }
            }.padding(32).frame(maxWidth: 860)
        }.frame(minWidth: 560, minHeight: 430)
            .onExitCommand { env.sheet = nil }
            .sheet(isPresented: $newSeason) {
                SeasonEditor(name: nextSeasonName, start: env.displayedSeason?.end ?? .now)
            }.onChange(of: env.selectedSeasonID) { env.sheet = nil; env.screen = .goals }
    }
    private func go(_ index: Int) { withAnimation(reduceMotion ? nil : Theme.Motion.spring) { page = max(0, min(6, index)) } }
    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 34, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
    }
}

private struct CountStat: View {
    let value: Double
    let unit: String
    let label: String
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = AppClock.now
    /// Stops the 30 fps timeline once the count-up has finished (it used to redraw for as long as the page was open).
    @State private var finished = false
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || finished)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(start) - delay
            let t = reduceMotion || finished ? 1 : min(1, max(0, elapsed / 0.8))
            VStack(alignment: .leading) {
                Text("\(Int((value * (1 - pow(1 - t, 3))).rounded()))\(unit)").font(.system(size: 46, weight: .bold)).monospacedDigit()
                Text(label).foregroundStyle(.secondary)
            }.opacity(reduceMotion ? 1 : min(1, t * 4)).offset(y: 8 * (1 - t))
        }
        .task {
            try? await Task.sleep(for: .seconds(max(0, delay) + 0.9))
            finished = true
        }
    }
}

private struct FocusClock: View {
    let stats: Recap
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width/2, y: size.height/2)
            let radius = min(size.width, size.height) / 2
            let maximum = max(1, stats.minutesByHour.max() ?? 0)
            for (hour, minutes) in stats.minutesByHour.enumerated() {
                let a = Double(hour) * .pi / 12 - .pi / 2
                let depth = radius * (0.48 + 0.48 * minutes / maximum)
                var wedge = Path()
                wedge.addArc(center: center, radius: depth, startAngle: .radians(a + 0.02), endAngle: .radians(a + 0.24), clockwise: false)
                wedge.addArc(center: center, radius: radius * 0.44, startAngle: .radians(a + 0.24), endAngle: .radians(a + 0.02), clockwise: true)
                wedge.closeSubpath()
                let fill: GraphicsContext.Shading = .color(minutes >= maximum * 0.65 ? Theme.progress : minutes > 0 ? Theme.progress.opacity(0.35) : Theme.surface3)
                context.fill(wedge, with: fill)
            }
            for (i, label) in [0, 6, 12, 18].map(TimeFormat.shortHour).enumerated() {
                let a = Double(i) * .pi / 2 - .pi / 2
                context.draw(Text(label).font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: center.x + cos(a)*radius*0.36, y: center.y + sin(a)*radius*0.36))
            }
        }.overlay {
            VStack(spacing: 0) {
                Text("\(Int(stats.beforeNoonPercent.rounded()))%").font(.title.bold()).monospacedDigit()
                Text("before noon").font(.caption2).foregroundStyle(.secondary)
            }
        }.aspectRatio(1, contentMode: .fit).frame(maxHeight: 365)
            .accessibilityLabel("\(Int(stats.beforeNoonPercent.rounded())) percent of focus time before noon")
    }
}

/// The season's actual weekly focus totals form the cover illustration.
private struct SeasonFocusProfile: View {
    let weeks: [[Double]]
    var body: some View {
        let totals = weeks.map { $0.reduce(0, +) }
        let peak = max(1, totals.max() ?? 0)
        HStack(alignment: .bottom, spacing: weeks.count > 26 ? 2 : 5) {
            ForEach(totals.indices, id: \.self) { week in
                let minutes = totals[week]
                Capsule()
                    .fill(minutes > 0 ? Theme.okText : Theme.line)
                    .frame(minWidth: 2, maxWidth: 9)
                    .frame(height: max(3, 48 * minutes / peak))
                    .help("Week \(week + 1): " + TimeFormat.duration(minutes: Int(minutes.rounded())))
                    .accessibilityLabel("Week \(week + 1), \(Int(minutes.rounded())) minutes focused")
            }
        }
    }
}

private struct SeasonHeatmap: View {
    let weeks: [[Double]]
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let maximum = max(1, weeks.flatMap { $0 }.max() ?? 0)
        VStack {
            HStack(alignment: .top, spacing: weeks.count > 26 ? 2 : 5) {
                ForEach(weeks.indices, id: \.self) { week in
                    VStack(spacing: 5) {
                        ForEach(weeks[week].indices, id: \.self) { day in
                            let minutes = weeks[week][day]
                            RoundedRectangle(cornerRadius: 3)
                                .fill(minutes == 0 ? Theme.surface3 : Theme.progress.opacity(0.25 + 0.75 * minutes / maximum))
                                .aspectRatio(1.7, contentMode: .fit)
                                .help("Week \(week + 1), day \(day + 1): " + TimeFormat.duration(minutes: Int(minutes.rounded())))
                        }
                    }.opacity(revealed ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.35).delay(Double(week) * 0.045), value: revealed)
                }
            }
            HStack { Text("Week 1"); Spacer(minLength: 0); if weeks.count > 1 { Text("Week \(weeks.count)") } }.font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: Double(weeks.count) * 60).onAppear { revealed = true }
    }
}
