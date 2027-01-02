import DoBearAI
import DoBearCore
import SwiftUI

/// Full-window, one-question-per-screen season onboarding.
struct OnboardingView: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @StateObject private var flow: OnboardingFlow
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.onboardingStatic) private var isStatic
  @State private var bearShown = false
  @State private var scroll = ScrollPosition(edge: .top)

  init(flow: OnboardingFlow? = nil) {
    _flow = StateObject(wrappedValue: flow ?? OnboardingFlow())
  }

  private var j: SeasonJourney { flow.journey }
  private var motion: Animation? { reduceMotion || isStatic ? nil : OB.spring }
  private var pageKey: String { "\(j.step.rawValue)" }

  var body: some View {
    Group {
      if flow.welcoming { WelcomePage(start: start, later: later).transition(.opacity) } else { steps.transition(.opacity) }
    }
    .launchRevealPage()
    .background(Theme.surface)
    .background {
      if !isStatic {
        SetupReturnKey {
          guard !LaunchRevealState.shared.active else { return false }
          if flow.welcoming { start(); return true }
          guard !flow.editingSite, !flow.searchingApps, flow.canContinue else { return false }
          next()
          return true
        }
      }
    }
    .onAppear {
      flow.attach(env)
      flow.enter(flow.journey.step)
    }
  }

  /// The page's Continue. The letter is signed on screen first, where the bear is showing.
  private func next() {
    flow.signThenAdvance(animated: bearShown && !reduceMotion && !isStatic && DS.motionEnabled) {
      withAnimation(motion) { flow.advance() }
    }
  }
  private func start() { withAnimation(motion) { flow.journey.welcomed = true } }
  private func later() { withAnimation(motion) { flow.setUpLater() } }

  private var steps: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 1200
      let inset: CGFloat = compact ? 32 : 48
      let top = min(44, max(12, (geo.size.height - 680) * 0.2))
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          topBar.padding(.top, 22)
          let page = OnboardingPage(flow: flow, compact: compact)
            .id(pageKey)
            .transition(pageTransition)
            .frame(maxWidth: .infinity, alignment: .leading)
          if j.step == .promise {
            page.padding(.top, top).padding(.bottom, 18).frame(maxHeight: .infinity, alignment: .topLeading)
          } else {
            ScrollView {
              page.padding(.top, top).padding(.bottom, 32)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            .scrollPosition($scroll)
            .onChange(of: pageKey) { withTransaction(Transaction(animation: nil)) { scroll.scrollTo(edge: .top) } }
          }
          footer.padding(.bottom, 24)
        }
        .frame(maxWidth: 640)
        .padding(.horizontal, inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
        if geo.size.width > 860 {
          SplashPanel(step: j.step, journey: j, plan: j.plan, signingSince: flow.signingSince)
            .onAppear { bearShown = true }.onDisappear { bearShown = false }
            .frame(width: min(geo.size.width * 0.38, 520))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(12)
        }
      }
      .background(Theme.surface)
    }
    .setupHintOverlay()
    .animation(motion, value: pageKey)
    .animation(motion, value: flow.busySkill)
    .animation(motion, value: flow.notice)
  }

  private var pageTransition: AnyTransition {
    let dx: CGFloat = flow.forward ? 28 : -28
    return .asymmetric(
      insertion: .offset(x: dx).combined(with: .opacity),
      removal: .offset(x: -dx * 0.6).combined(with: .opacity))
  }

  private var topBar: some View {
    HStack(spacing: 16) {
      Spacer()
      ChapterProgress(step: j.step).setupHint("\(j.step.chapter) · Step \(j.step.rawValue + 1) of 7")
      Spacer()
    }
    .frame(height: 32)
    .overlay(alignment: .trailing) { Button("Set up later", action: later).buttonStyle(OBQuietStyle(color: Theme.muted)) }
  }

  private var footer: some View {
    HStack(spacing: 12) {
      if j.step != .start {
        Button(action: { withAnimation(motion) { flow.back() } }) {
          HStack(spacing: 6) { Image(systemName: "arrow.left").font(.system(size: 11, weight: .semibold)); Text("Back") }
        }
        .buttonStyle(OBQuietStyle()).keyboardShortcut(.leftArrow, modifiers: .command)
      }
      Spacer()
      Button(action: next) {
        HStack(spacing: 8) {
          Text(flow.continueTitle)
          Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold))
        }
      }
      .buttonStyle(OBPrimaryStyle()).keyboardShortcut(.defaultAction).disabled(!flow.canContinue)
    }
    .frame(height: 48)
    .padding(.top, 12)
    .overlay(alignment: .top) { Rectangle().fill(Theme.line.opacity(0.7)).frame(height: 1) }
  }
}

/// First launch: the launch animation's bear lands here.
struct WelcomePage: View {
  let start: () -> Void
  let later: () -> Void
  var body: some View {
    VStack(spacing: 0) {
      BearMark(mood: .alert, size: 96, tile: true).launchRevealLogoAnchor().padding(.bottom, 28)
      Text("Welcome to DoBear").font(.system(size: 42, weight: .semibold)).tracking(-1.3).foregroundStyle(Theme.ink)
      Text("Turn 12 weeks of goals into time on your calendar.")
        .font(.system(size: 17)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).padding(.top, 12)
      Button(action: start) {
        HStack(spacing: 8) {
          Text("Set up my season")
          Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold))
        }
      }
      .buttonStyle(OBPrimaryStyle()).keyboardShortcut(.defaultAction).padding(.top, 36)
      Button("Look around first", action: later).buttonStyle(OBQuietStyle()).padding(.top, 10)
    }
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Sidebar: setup was left part-way.
struct SetupLaterCard: View {
  static let hiddenKey = "setup.cardHidden"
  @EnvironmentObject var env: AppEnvironment
  @AppStorage(SetupLaterCard.hiddenKey) private var hidden = false
  var body: some View {
    if env.setupWaiting && !hidden {
      Button { withAnimation(DS.animation(Theme.Motion.spring)) { env.showOnboarding = true } } label: {
        HStack(spacing: 8) {
          Text("Continue setup").font(Theme.Font.bodyMedium.weight(.semibold)).foregroundStyle(Theme.ink)
          Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
          Spacer(minLength: 24)
        }
        .padding(.horizontal, 12).frame(height: 40)
        .background(Theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
      .buttonStyle(CardButtonStyle(radius: 10))
      .overlay(alignment: .trailing) {
        Button { withAnimation(DS.animation(Theme.Motion.spring)) { hidden = true } } label: {
          Image(systemName: "xmark").font(Theme.Font.inlineClose).foregroundStyle(Theme.muted).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.trailing, 5).accessibilityLabel("Hide")
      }
      .padding(.bottom, 8)
    }
  }
}

/// The default button alone doesn't receive Return while a multiline editor is active.
private struct SetupReturnKey: NSViewRepresentable {
  var advance: () -> Bool

  final class Host: NSView {
    var advance: (() -> Bool)?
    var token: Any?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard window != nil else { return }
      token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, let window = self.window, event.window === window, window.isKeyWindow,
              window.attachedSheet == nil, event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty else { return event }
        if event.isARepeat { return nil }
        if let editor = window.firstResponder as? NSTextView {
          // A text box with lines of its own takes Return as a new line; one-line fields continue.
          if editor.hasMarkedText() || !editor.isFieldEditor { return event }
        }
        return self.advance?() == true ? nil : event
      }
    }
    func stop() {
      if let token { NSEvent.removeMonitor(token) }
      token = nil
    }
  }
  func makeNSView(context: Context) -> Host { Host() }
  func updateNSView(_ view: Host, context: Context) { view.advance = advance }
  static func dismantleNSView(_ view: Host, coordinator: ()) { view.stop() }
}

/// One hairline segment per chapter; the current one is long and ink.
struct ChapterProgress: View {
  let step: OnboardingStep
  @Namespace private var ns
  var body: some View {
    HStack(spacing: 4) {
      ForEach(OnboardingStep.allCases, id: \.rawValue) { s in
        ZStack {
          Capsule().fill(s.rawValue < step.rawValue ? Theme.ink.opacity(0.55) : Theme.line)
          if s == step { Capsule().fill(Theme.ink).matchedGeometryEffect(id: "now", in: ns) }
        }
        .frame(width: s == step ? 24 : 8, height: 4)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(step.chapter), step \(step.rawValue + 1) of \(OnboardingStep.allCases.count)")
  }
}

