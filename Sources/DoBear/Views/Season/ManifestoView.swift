import AppKit
import DoBearAI
import DoBearCore
import SwiftUI

/// The season manifesto: a letter to yourself. One column on paper: the season and its dates, the title, the letter,
/// then the signature. The sheet is as tall as the letter, up to the screen. Edit opens the same text in place.
struct ManifestoView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @StateObject private var request = CoachUIRequest()
  @StateObject private var editor = LiveTextController()
  @State private var draft = Manifesto()
  @State private var name = ""
  @State var editing = false
  @State private var loaded = false
  /// The letter as it was opened, to tell what was written since.
  @State private var opened = Manifesto()
  /// The window the sheet sits in, which limits its size. nil reads the presenting window.
  var container: CGSize? = nil
  /// Snapshots only: show this manifesto instead of the stored one.
  var preview: Manifesto? = nil

  private typealias L = Theme.Letter
  private static let column: CGFloat = 620
  private static let barHeight: CGFloat = 52
  private static let bodySize: CGFloat = 17, bodySpacing: CGFloat = 8

  /// Room for the sheet: the window's width, and from the top of the window down to the bottom of the screen.
  private var limit: CGSize {
    if let container { return CGSize(width: container.width - 80, height: container.height - 56) }
    guard let window = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow, let screen = window.screen ?? NSScreen.main else {
      return CGSize(width: 1020, height: 664)
    }
    return CGSize(width: window.frame.width - 80, height: window.frame.maxY - screen.visibleFrame.minY - 72)
  }

  var body: some View {
    Group {
      if let season = env.displayedSeason {
        VStack(spacing: 0) {
          bar(season)
          LetterFit(maxHeight: max(360, limit.height - Self.barHeight)) {
            // Laid out only to learn how tall the letter is.
            page(season, measuring: true).hidden().accessibilityHidden(true).allowsHitTesting(false)
            ScrollView {
              page(season, measuring: false).overlayScroller()
            }
            .scrollBounceBehavior(.basedOnSize)
          }
          .clipped()
        }
        .frame(width: min(780, max(560, limit.width)))
        .background(LinearGradient(colors: [Theme.paper, L.paperEdge], startPoint: .top, endPoint: .bottom))
        // Paper stays paper in dark mode, so everything on it uses the light palette.
        .environment(\.colorScheme, .light)
        .onAppear { load(season) }
        // A letter closed before it is signed stays a draft. A signed one changes only when it is signed again.
        .keepsTyping(season.id, value: [draft.title, draft.lead ?? "", draft.body]) { keepDraft(season.id) }
        .onDisappear { keepDraft(season.id) }
      } else {
        Text("No season yet").font(Theme.Font.title).foregroundStyle(Theme.muted).frame(width: 480, height: 240)
          .overlay(alignment: .topTrailing) { IconButton("xmark", label: "Close", size: 28) { env.sheet = nil }.padding(14) }
      }
    }
    .onExitCommand { env.sheet = nil }
    .modifier(CoachRequestPresentation(request: request))
  }

  // MARK: Bar

  private func bar(_ season: Season) -> some View {
    HStack(spacing: 8) {
      if draft.draftedByCoach, !draft.isSigned || editing {
        Text("Draft").font(Theme.Font.caption).foregroundStyle(Theme.paperLabel)
      }
      Spacer()
      if editing {
        if store.settings.ai.enabled {
          if request.busy { CoachThinking(coach: env.coach) }
          Button { coachDraft(season) } label: { HStack(spacing: 6) { CoachMark(size: 13); Text("Draft with Coach") } }
            .buttonStyle(.ds(.secondary)).disabled(request.busy)
        }
        if season.manifesto.isSigned {
          Button("Cancel") { draft = resolved(season); name = draft.signedName ?? name; editing = false }
            .buttonStyle(.ds(.ghost, size: .small))
        } else {
          Button("Save draft") { persist(season, sign: false) }.buttonStyle(.ds(.ghost, size: .small))
        }
        Button(season.manifesto.isSigned ? "Sign again" : "Sign") { persist(season, sign: true); editing = false }
          .buttonStyle(.ds(.primary, size: .small))
          .keyboardShortcut(.defaultAction)
          .disabled(name.trimmed.isEmpty || draft.body.trimmed.isEmpty)
      } else {
        Button("Edit") { editing = true }.buttonStyle(.ds(.ghost, size: .small))
      }
      IconButton("xmark", label: "Close", size: 28, tint: Theme.paperLabel) { env.sheet = nil }
    }
    .padding(.leading, 20).padding(.trailing, 14).frame(height: Self.barHeight)
  }

  // MARK: Letter

  private func page(_ season: Season, measuring: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("\(season.title) · \(range(season))")
        .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(L.gold)
      title(measuring).padding(.top, 14)
      lead(measuring)
      letter(measuring).padding(.top, 26)
      signature(measuring).padding(.top, 38)
    }
    .frame(maxWidth: Self.column, alignment: .leading)
    .padding(.horizontal, 40).padding(.top, 20).padding(.bottom, 56)
    .frame(maxWidth: .infinity)
  }

  private static let titleFont = Font.system(size: 38, weight: .bold)

  @ViewBuilder private func title(_ measuring: Bool) -> some View {
    if editing, !measuring {
      TextField("", text: $draft.title, prompt: Text("Title").foregroundStyle(L.gold.opacity(0.6)), axis: .vertical)
        .textFieldStyle(.plain).font(Self.titleFont).tracking(-0.9).foregroundStyle(Theme.paperInk).lineLimit(1...4)
        .accessibilityLabel("Title")
    } else {
      Text(draft.title.trimmed.isEmpty ? ManifestoWriter.defaultTitle : draft.title)
        .font(Self.titleFont).tracking(-0.9).foregroundStyle(Theme.paperInk)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
  }

  @ViewBuilder private func lead(_ measuring: Bool) -> some View {
    let font = Font.system(size: 19, weight: .medium)
    if editing, !measuring {
      TextField("", text: Binding(get: { draft.lead ?? "" }, set: { draft.lead = $0 }),
                prompt: Text("Opening line").foregroundStyle(L.gold.opacity(0.6)), axis: .vertical)
        .textFieldStyle(.plain).font(font).lineSpacing(5).foregroundStyle(Theme.paperInk).lineLimit(1...5)
        .accessibilityLabel("Opening line").padding(.top, 18)
    } else if editing || !(draft.lead ?? "").trimmed.isEmpty {
      Text((draft.lead ?? "").trimmed.isEmpty ? " " : draft.lead!)
        .font(font).lineSpacing(5).foregroundStyle(Theme.paperInk)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 18)
    }
  }

  @ViewBuilder private func letter(_ measuring: Bool) -> some View {
    if editing, !measuring {
      LiveTextEditor(text: $draft.body, style: LiveTextStyle(size: Self.bodySize, lineSpacing: Self.bodySpacing, ink: NSColor(L.brown), markdown: false),
                     minHeight: 160, label: "Season letter", controller: editor)
    } else if editing {
      // The plain text with its blank lines, as the editor shows it, and a spare line to type on.
      Text(draft.body + "\n ").font(.system(size: Self.bodySize)).lineSpacing(Self.bodySpacing)
        .fixedSize(horizontal: false, vertical: true).frame(minHeight: 160, alignment: .top)
    } else {
      VStack(alignment: .leading, spacing: 20) {
        ForEach(Array(ManifestoWriter.paragraphs(draft.body).enumerated()), id: \.offset) { _, p in
          Text(p).font(.system(size: Self.bodySize)).lineSpacing(Self.bodySpacing).foregroundStyle(L.brown)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .textSelection(.enabled)
    }
  }

  private func signature(_ measuring: Bool) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if editing, draft.signatureImage != nil {
        // The drawn signature stays unless they choose to type one.
        HStack(alignment: .bottom, spacing: 14) {
          SignatureMark(manifesto: draft, ink: Theme.paperInk, height: 58, width: 320)
          Button("Type it instead") {
            draft.signatureImage = nil
            name = store.settings.userName
          }.buttonStyle(.ds(.ghost, size: .small))
        }.frame(height: 58, alignment: .bottomLeading)
        Rectangle().fill(Theme.paperRule).frame(width: 260, height: 1)
      } else if editing {
        if measuring {
          Color.clear.frame(height: 58)
        } else {
          TextField("", text: $name, prompt: Text("Sign your name").font(.system(size: 17)).foregroundStyle(L.gold.opacity(0.7)))
            .textFieldStyle(.plain).font(signatureFont(size: 42)).foregroundStyle(Theme.paperInk).frame(height: 58)
            .accessibilityLabel("Signature")
        }
        Rectangle().fill(Theme.paperRule).frame(width: 260, height: 1)
      } else {
        SignatureMark(manifesto: draft, ink: Theme.paperInk, height: 64, width: 320, typedSize: 42)
          .frame(height: 64, alignment: .bottomLeading)
      }
      if !editing {
        Text(draft.signedAt.map { "Signed " + TimeFormat.longDate($0, year: true) } ?? "Not signed yet")
          .font(.system(size: 13)).foregroundStyle(L.gold)
      }
    }
  }

  // MARK: Data

  private func range(_ s: Season) -> String {
    let sameYear = AppCalendar.current.isDate(s.start, equalTo: s.lastDay, toGranularity: .year)
    return (sameYear ? TimeFormat.longDate(s.start, now: s.start) : TimeFormat.longDate(s.start, year: true)) + " – " + TimeFormat.longDate(s.lastDay, year: true)
  }

  private func resolved(_ season: Season) -> Manifesto {
    var m = ManifestoWriter.resolved(preview ?? season.manifesto, data: store.data, seasonID: season.id)
    if m.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      // Nothing written yet: start from the local draft so the page is never blank (AI off works the same).
      let f = ManifestoWriter.fallback(data: store.data, seasonID: season.id)
      m.body = f.body
      if (m.lead ?? "").trimmed.isEmpty { m.lead = f.lead }
      if m.title.trimmed.isEmpty { m.title = f.title }
    }
    // The card synthesizes a lead from the opening sentence. Don't print it twice in the letter.
    if let lead = m.lead?.trimmed, m.body.trimmed.hasPrefix(lead) { m.lead = nil }
    return m
  }

  private func load(_ season: Season) {
    guard !loaded else { return }
    loaded = true
    draft = resolved(season)
    opened = draft
    name = draft.signedName ?? store.settings.userName
    if !draft.isSigned && preview == nil { editing = true }
  }

  private func coachDraft(_ season: Season) {
    // Only the owner's own words go along as "message"; goal titles, whys and habits come from the gateway.
    let own = ManifestoWriter.isOwnerWritten(draft) ? draft.body : ""
    request.prepare(.draftManifesto, env: env, words: own) {
      guard let s = $0.manifesto else { return }
      if !s.title.isEmpty { draft.title = s.title }
      if !s.body.isEmpty { draft.body = s.body }
      if let lead = s.lead, !lead.isEmpty { draft.lead = lead }
      draft.draftedByCoach = true
    }
  }

  private func keepDraft(_ id: UUID) {
    guard editing, preview == nil, [draft.title, draft.lead ?? "", draft.body] != [opened.title, opened.lead ?? "", opened.body],
          let season = store.data.seasons.first(where: { $0.id == id && !$0.isDeleted }),
          !season.manifesto.isSigned else { return }
    write(season, sign: false)
  }

  private func persist(_ season: Season, sign: Bool) {
    write(season, sign: sign)
    if !sign { env.sheet = nil }
  }

  private func write(_ season: Season, sign: Bool) {
    var updated = season
    var m = season.manifesto
    m.title = draft.title.trimmed
    m.lead = (draft.lead ?? "").trimmed.isEmpty ? nil : draft.lead?.trimmed
    m.body = ManifestoWriter.paragraphs(draft.body).joined(separator: "\n\n")
    m.draftedByCoach = draft.draftedByCoach
    if sign {
      // Re-signing here types the name, which replaces a drawn signature from setup.
      if draft.signatureImage == nil || m.signedName != name.trimmed { m.signatureImage = nil }
      m.signedName = name.trimmed
      m.signedAt = AppClock.now
    }
    updated.manifesto = m
    updated.updatedAt = AppClock.now
    store.upsert(updated, in: \.seasons)
    draft = m
    opened = m
  }
}

/// Two views: a copy that is only measured, and the scrolling letter. As tall as the letter needs, up to `maxHeight`.
private struct LetterFit: Layout {
  let maxHeight: CGFloat
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 780
    let height = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
    return CGSize(width: width, height: min(maxHeight, height.rounded(.up)))
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    subviews.last?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

private extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
