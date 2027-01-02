import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI
import UniformTypeIdentifiers

/// One panel for both cards: the picture, its format, the words to post, and three ways out. Nothing is written or sent
/// until one of the buttons is clicked.
struct SharePanel: View {
  let card: ShareCard
  @State private var format: ShareFormat
  @State private var line: String
  @State private var showNames = false
  @State private var done: Action?
  @State private var problem: String?
  @State private var anchor = ShareAnchor.Box()
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private enum Action { case image, line, saved }

  init(card: ShareCard, format: ShareFormat = .story) {
    self.card = card
    _format = State(initialValue: format)
    _line = State(initialValue: card.postLine)
  }

  private var isClimb: Bool { if case .climb = card { true } else { false } }
  private var namesShown: Bool { showNames && format.hasBackground }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text(card.panelTitle).font(Theme.Font.heading).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
        Spacer()
        IconButton("xmark", label: "Close", size: 26) { dismiss() }.keyboardShortcut(.cancelAction)
      }
      HStack(alignment: .top, spacing: 26) {
        preview
        controls
      }
    }
    .padding(24).frame(width: 680).background(Theme.surface)
  }

  private var preview: some View {
    ZStack {
      RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.surface2)
      ShareCardView(card: card, format: format, showNames: namesShown)
        .clipShape(RoundedRectangle(cornerRadius: format.hasBackground ? 10 : 0, style: .continuous))
        .padding(14)
        .id(format)
        .transition(.opacity)
    }
    .frame(width: 292, height: 480)
    .animation(DS.animation(reduceMotion ? Theme.Motion.fadeReduced : Theme.Motion.surface), value: format)
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 18) {
      SegmentedPills(values: ShareFormat.allCases, selection: $format, stretch: true) { $0.rawValue }
        .accessibilityElement(children: .contain).accessibilityLabel("Format")
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Post").font(Theme.Font.uiMedium).foregroundStyle(Theme.ink2)
          Spacer()
          LinkButton(title: done == .line ? "Copied" : "Copy") { copyLine() }
            .accessibilityLabel("Copy the post").disabled(line.isEmpty)
        }
        TextField("Post", text: $line, prompt: Text("Say something"), axis: .vertical).lineLimit(2...4)
          .padding(.vertical, 8).fieldWell(height: 52)
          .accessibilityLabel("Post")
      }
      if isClimb {
        Toggle("Show goal names", isOn: $showNames).font(Theme.Font.uiMedium)
          .disabled(!format.hasBackground)
          .help(format.hasBackground ? "" : "Story and Square only")
      }
      Text(card.note).font(Theme.Font.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if let problem {
        Text(problem).font(Theme.Font.caption).foregroundStyle(Theme.badText).fixedSize(horizontal: false, vertical: true)
      }
      VStack(spacing: 8) {
        Button { share() } label: { Label("Share…", systemImage: "square.and.arrow.up") }
          .buttonStyle(.ds(.primary, size: .large, fullWidth: true))
          .background(ShareAnchor(box: anchor))
        HStack(spacing: 8) {
          Button(done == .image ? "Copied" : "Copy image") { copyImage() }
            .buttonStyle(.ds(.secondary, size: .large, fullWidth: true))
          Button(done == .saved ? "Saved" : "Save…") { save() }
            .buttonStyle(.ds(.secondary, size: .large, fullWidth: true))
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 480)
  }

  // MARK: Actions

  private func png() -> Data? {
    let data = ShareRender.png(card, format, showNames: namesShown)
    problem = data == nil ? "Couldn’t make the picture. Try again." : nil
    return data
  }

  private func finished(_ action: Action) {
    done = action
    Task {
      try? await Task.sleep(for: .seconds(1.6))
      if done == action { done = nil }
    }
  }

  private func copyLine() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(line, forType: .string)
    finished(.line)
  }

  private func copyImage() {
    guard let data = png() else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setData(data, forType: .png)
    finished(.image)
  }

  private func save() {
    guard let data = png() else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = card.fileName + ".png"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try data.write(to: url, options: .atomic)
      finished(.saved)
    } catch { problem = "Couldn’t save the picture. " + error.localizedDescription }
  }

  /// The share sheet needs a file. One is kept in the temporary folder and replaced each time.
  private func share() {
    guard let data = png(), let view = anchor.view else { return }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(card.fileName + ".png")
    do { try data.write(to: url, options: .atomic) } catch {
      problem = "Couldn’t make the picture. " + error.localizedDescription
      return
    }
    NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
  }
}

/// The view macOS points the share sheet at.
private struct ShareAnchor: NSViewRepresentable {
  final class Box { weak var view: NSView? }
  let box: Box
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    box.view = view
    return view
  }
  func updateNSView(_ view: NSView, context: Context) { box.view = view }
}

// MARK: - Where it opens from

/// Insights, beside "Focus by time of day". Before there is a clock, it says how long is left.
struct ShareClockButton: View {
  @EnvironmentObject private var store: DataStore
  @EnvironmentObject private var env: AppEnvironment
  @State private var card: ShareCard?

  var body: some View {
    if ShareCards.isOn {
      let left = BearClock.firstCardDays - Achievements.focusDays(store.sessions, through: AppClock.now, calendar: env.calendar).count
      if left > 0 {
        Text(Self.waiting(left)).font(Theme.Font.body).foregroundStyle(Theme.muted)
      } else {
        ShareButton(label: "Share your focus clock") {
          card = .clock(BearClock(sessions: store.sessions, through: AppClock.now, calendar: env.calendar))
        }
        .shareSheet($card)
      }
    }
  }

  static func waiting(_ days: Int) -> String {
    "\(ShareCard.count(days, "more focus day")) until your focus clock"
  }
}

/// The season recap, and Insights beside "Goal progress". Hidden when no shareable goal has a milestone.
struct ShareClimbButton: View {
  @EnvironmentObject private var store: DataStore
  @EnvironmentObject private var env: AppEnvironment
  @State private var card: ShareCard?

  var body: some View {
    if ShareCards.isOn, let season = env.displayedSeason,
       let climb = SeasonClimb(season: season, goals: store.goals, milestones: store.milestones, now: AppClock.now, calendar: env.calendar) {
      ShareButton(label: "Share your climb") { card = .climb(climb) }
        .shareSheet($card)
    }
  }
}

private struct ShareButton: View {
  let label: String
  let action: () -> Void
  var body: some View {
    Button(action: action) { Label("Share", systemImage: "square.and.arrow.up") }
      .buttonStyle(.ds(.ghost, size: .small)).accessibilityLabel(label).help(label)
  }
}

private extension View {
  func shareSheet(_ card: Binding<ShareCard?>) -> some View {
    sheet(isPresented: Binding(get: { card.wrappedValue != nil }, set: { if !$0 { card.wrappedValue = nil } })) {
      if let card = card.wrappedValue { SharePanel(card: card).doBearAppearance() }
    }
  }
}
