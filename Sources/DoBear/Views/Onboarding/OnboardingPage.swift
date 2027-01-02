import DoBearAI
import DoBearCore
import DoBearFocus
import SwiftUI

/// One chapter of setup: a label, a big question and the controls that answer it.
struct OnboardingPage: View {
  @ObservedObject var flow: OnboardingFlow
  let compact: Bool
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State var dictation = LocalDictation()
  @State var showRaw = false
  @State var dragging: UUID?
  @State var openGoal: UUID?
  @State var choosingKind: UUID?
  @State var openMilestones: Set<UUID> = []
  @Namespace var ns


  var j: SeasonJourney { flow.journey }
  var endText: String { TimeFormat.longDate(j.lastDay) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header.padding(.bottom, compact ? 16 : 22)
      if let notice = flow.notice {
        OBBanner(text: notice, dismiss: { flow.notice = nil }).padding(.bottom, 20)
      }
      if let skill = flow.busySkill, flow.wholePageLoading {
        CoachThinkingView(phrases: skill.thinkingPhrases).frame(maxWidth: 520).reveal(0)
      } else if let preview = flow.pendingPreview {
        previewCard(preview).reveal(0)
      } else {
        content
      }
    }
  }

  // MARK: Header

  /// Names the actual operation while the coach works.
  static func busyTitle(_ skill: CoachSkill) -> String {
    switch skill {
    case .draftMilestones: return "Redrafting milestones…"
    case .draftSeasonGoals: return "Building your season…"
    case .seasonInterview: return "Reading what you wrote…"
    case .draftManifesto: return "Writing your season letter…"
    default: return "Working…"
    }
  }

  var title: String {
    if flow.pendingPreview != nil { return "Check what gets sent" }
    if let skill = flow.busySkill, flow.wholePageLoading { return Self.busyTitle(skill) }
    switch j.step {
    case .start: return flow.isNewSeason ? "Plan your next season" : "Plan your first season"
    case .dream: return "What do you want done by \(endText)?"
    case .questions: return j.questionsFromCoach ? "A few questions" : "Order your goals"
    case .week: return "When are you free to work on this?"
    case .goals: return "Your season plan"
    case .promise: return "Your season letter"
    case .launch: return j.plan?.isEmpty == false ? "Your first week" : "Setup done"
    }
  }

  var header: some View {
    Text(title)
      .font(.system(size: compact ? 34 : 42, weight: .semibold)).tracking(compact ? -0.9 : -1.3)
      .lineSpacing(-2).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
      .reveal(0)
  }

  // MARK: Content switch

  @ViewBuilder var content: some View {
    switch j.step {
    case .start: if flow.isNewSeason { carryOver } else { welcome }
    case .dream: dream
    case .questions: questions
    case .week: week
    case .goals: goals
    case .promise: promise
    case .launch: launch
    }
  }

  // MARK: Preview before send

  func previewCard(_ p: GatewayPreview) -> some View {
    OBCard(padding: 22) {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 12) {
          BearMark(mood: .warm, size: 30, tile: true)
          Text("Send to \(p.destination.displayName)?").font(.system(size: 15, weight: .semibold))
        }
        Text("This also covers your later answers and weekly hours.").font(.system(size: 13)).foregroundStyle(Theme.ink2)
        Button { withAnimation(OB.surface) { showRaw.toggle() } } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(Theme.Font.chevron).rotationEffect(.degrees(showRaw ? 90 : 0))
            Text("See what’s sent")
          }
        }.buttonStyle(OBQuietStyle(color: Theme.ink2)).padding(.leading, -12)
        if showRaw {
          ScrollView {
            Text(verbatim: p.rawPrompt).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink2)
              .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
          }
          .frame(maxHeight: 180)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface2))
          .transition(.opacity)
        }
        HStack(spacing: 10) {
          Button { flow.approve(p) } label: { Text("Send") }.buttonStyle(OBPrimaryStyle())
          Button("Skip") { flow.skipCoach() }.buttonStyle(OBQuietStyle())
        }
      }
    }
    .frame(maxWidth: 580)
  }
}
