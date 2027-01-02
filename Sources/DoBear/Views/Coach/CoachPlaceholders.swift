import SwiftUI
import DoBearCore
import DoBearAI
import DoBearPlanner

enum CoachTab: Hashable { case chat, suggestions }

/// Coach: Chat (the conversation and its input, nothing else) and Suggestions (one list, most urgent first). Typing "/"
/// in the input lists every planning action. Whatever waits for review is one card pinned at the bottom. AI off: Suggestions only.
struct CoachView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @Environment(\.openSettings) private var openSettings
  @ObservedObject var proactive = CoachProactive.shared
  private var chat: CoachConversation { env.coachChat }
  private var runner: CoachRunner { chat.runner }
  private var items: [CoachItem] { chat.items }
  @State private var catchUp = false
  @State private var noteSheet = false
  @State private var note = ""
  @State private var promptInfo = false
  /// The proposal whose review sheet opens as soon as it is pinned (Review on a card in the chat).
  @State private var reviewing: UUID?

  private var history: [CoachTurn] { chat.history }

  private var aiOn: Bool { store.settings.ai.enabled }

  var body: some View {
    if aiOn {
      CoachThread(chat: chat) { page }.modifier(CoachRunnerPresentation(runner: runner))
        .onAppear {
          chat.setViewing(true); proactive.attach(env); consumePending()
          if env.notice == CoachRunner.repliedAway || env.notice == CoachRunner.failedAway { env.notice = nil }
        }
        .onDisappear { chat.setViewing(false) }
        .onChange(of: proactive.pendingQuestion) { consumePending() }
        .onChange(of: proactive.pendingAsk) { consumePending() }
        .onChange(of: proactive.pendingTaskUnblock) { consumePending() }
        .onChange(of: proactive.pendingBreakdown) { consumePending() }
        .modifier(WhenCoachIsFree(runner: runner) { consumePending() })
        .onChange(of: proactive.pendingCapability) { consumePending() }
        .onChange(of: proactive.pendingNudge) { consumePending() }
        .sheet(isPresented: $noteSheet) { noteEditor }
        .sheet(isPresented: $promptInfo) { CoachPromptInfoSheet { promptInfo = false }.doBearAppearance() }
    } else {
      page
    }
  }

  private var page: some View {
    let suggestions = CoachSuggestionList.current(env)
    return VStack(alignment: .leading, spacing: 14) {
      header
      if aiOn {
        SegmentedPills(values: [CoachTab.chat, .suggestions], selection: Binding(get: { chat.tab }, set: { chat.tab = $0 }),
                       badge: { $0 == .suggestions ? suggestions.count : 0 }) { $0 == .chat ? "Chat" : "Suggestions" }
      }
      if aiOn && chat.tab == .chat {
        conversation
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            if !aiOn {
              if store.settings.ai.needsSetup && !env.coachSetupDismissed { CoachSetupCard() } else { enableAICard }
              if catchUp { CoachCatchUpCard(close: { catchUp = false }) }
            }
            CoachSuggestionList(suggestions: suggestions, busy: runner.busy, ask: suggestChanges, chat: talk)
            RecentAppliedSuggestions(limit: 3)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 3).overlayScroller()
        }
      }
      VStack(spacing: 10) {
        pinned
        if aiOn && chat.tab == .chat { CoachInputBar(runner: runner, stop: chat.stop, history: history.count, command: command) { ask($0) } }
      }
      .frame(maxWidth: Self.column).frame(maxWidth: .infinity)
    }
    .padding(.horizontal, Theme.Layout.pageGutter).padding(.top, Theme.Layout.pageTop).padding(.bottom, 20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private static let column: CGFloat = 780

  // MARK: Header

  private var header: some View {
    HStack(spacing: 10) {
      if aiOn { CoachMark(size: 24, mood: runner.busy ? .for(context: .thinking) : .for(context: .coachHeader), headphones: runner.busy) }
      Text("Coach").font(Theme.Font.page).tracking(-0.4)
      Spacer()
      if aiOn && !items.isEmpty {
        Button("New chat") { chat.clear(); chat.tab = .chat }.buttonStyle(.ds(.secondary))
      }
      if !aiOn { planMenu }
      SettingsLink { Image(systemName: "bell") }
        .simultaneousGesture(TapGesture().onEnded { SettingsRouter.open(NudgeSettingsGroup.pane, setting: "Nudges") })
        .buttonStyle(.ds(.secondary)).fixedSize()
        .help("Nudge settings").accessibilityLabel("Nudge settings")
      if aiOn {
        Menu {
          Button("What Coach is told") { promptInfo = true }
          Button("Coach rules") { settings("Coach rules") }
          Button("What Coach can see") { settings("What Coach can see") }
          Divider()
          Button("AI settings") { settings("Coach") }
        } label: { Image(systemName: "info.circle") }
          .menuStyle(.button).buttonStyle(.ds(.secondary)).menuIndicator(.hidden).fixedSize()
          .help("About Coach").accessibilityLabel("About Coach")
      }
    }
    .frame(minHeight: Theme.Layout.headerHeight)
  }

  private func settings(_ setting: String) {
    SettingsRouter.open("Coach", setting: setting)
    openSettings()
  }

  /// Coach off: there is no message field for commands, so the planning that needs no Coach has a menu.
  private var planMenu: some View {
    Menu {
      Button("Plan today") { env.present(env.planDay()) }
      Button("Plan week") { env.selectedDate = AppClock.now; env.planWeek() }
      Button(CoachCapability.replanDay.title) { env.present(env.replanDayPlan()) }
      Divider()
      Button(CoachCapability.catchUp.title) { run(.catchUp) }
    } label: {
      HStack(spacing: 5) { Text("Plan"); Image(systemName: "chevron.down").font(Theme.Font.chevron) }
    }
      .menuStyle(.button).buttonStyle(.ds(.secondary)).fixedSize()
  }

  /// A "/" command from the message field. Words written after it make it a message of its own.
  private func command(_ c: CoachCommand, target: UUID?, words: String) {
    guard !runner.busy else { return }
    if c == .task { if let target { breakDown(target) }; return }
    if c == .goal { if let target { run(.breakDownGoal, goal: target) }; return }
    if c == .note { note = words; noteSheet = true; return }
    let asked = c == .planToday || c == .planTodayCoach ? "Plan today" : c.capability?.asked ?? c.title
    guard words.isEmpty else {
      return converse(asked + ": " + words, question: asked + ": " + words, coachDraft: c == .planTodayCoach)
    }
    if let capability = c.capability { run(capability) }
    else if c == .planTodayCoach { converse("Plan today with Coach", question: asked, coachDraft: true) }
    else { ask(asked) }
  }

  // MARK: Chat

  @ViewBuilder private var conversation: some View {
    let waiting = Set(chat.decisions)
    if items.isEmpty && !runner.busy {
      VStack(spacing: 14) {
        CoachMark(size: 52, mood: .for(context: .chatIdle))
        Text("Where do you want to start?").font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink)
        HStack(spacing: 8) {
          Button("Plan today") { ask("Plan today") }
          Button(CoachCapability.planWeek.title) { run(.planWeek) }
          Button(CoachCapability.catchUp.title) { run(.catchUp) }
        }
        .buttonStyle(.ds(.secondary))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollViewReader { reader in
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            ForEach(items.filter { !waiting.contains($0.id) }) { row($0).id($0.id) }
            if env.screen == .coach { CoachShuffle(chat: chat, coach: env.coach).transition(.identity) }
            Color.clear.frame(height: 1).id("end")
          }
          .frame(maxWidth: Self.column, alignment: .leading).frame(maxWidth: .infinity)
          .padding(.vertical, 3).overlayScroller()
        }
        .defaultScrollAnchor(.bottom)
        .onChange(of: items.count) { reader.scrollTo("end") }
        .onChange(of: runner.busy) { reader.scrollTo("end") }
      }
    }
  }

  /// The one thing waiting for the owner: the pending proposal, else (in the chat) the newest card to review.
  @ViewBuilder private var pinned: some View {
    if let proposal = store.pendingChangeSet {
      ProposalReview(proposal: proposal, reviewing: reviewing == proposal.id).id(proposal.id)
    } else if aiOn, chat.tab == .chat, let id = chat.decisions.last, let item = items.first(where: { $0.id == id }) {
      VStack(alignment: .trailing, spacing: 4) {
        if chat.decisions.count > 1 {
          Text("1 of \(chat.decisions.count)").font(Theme.Font.caption).monospacedDigit().foregroundStyle(Theme.muted)
        }
        ViewThatFits(in: .vertical) {
          row(item)
          ScrollView { row(item).overlayScroller() }
        }
        // Room for a task broken into five parts; the smallest window still shows the last message.
        .frame(maxHeight: 390).fixedSize(horizontal: false, vertical: true)
      }
      .id(id)
    }
  }

  /// AI off: one compact card; the setting is the owner's to flip in AI settings.
  private var enableAICard: some View {
    HStack(spacing: 10) {
      CoachMark(size: 18, mood: .for(context: .chatIdle))
      Text("Turn on Coach to chat").font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
      Spacer(minLength: 8)
      SettingsLink { Text("AI settings") }
        .buttonStyle(.ds(.secondary, size: .small))
        .simultaneousGesture(TapGesture().onEnded { SettingsRouter.open("Coach") })
    }
    .padding(12)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.line))
  }

  /// A reply with what it asks of the owner in bold.
  private static func reply(_ text: String) -> Text {
    CoachAsk.parts(text).reduce(Text(verbatim: "")) { all, part in
      all + Text(verbatim: part.text).font(part.asks ? Theme.Font.bodyLargeStrong : Theme.Font.bodyLarge)
    }
  }

  @ViewBuilder private func row(_ item: CoachItem) -> some View {
    switch item {
    case .user(let id, let t):
      VStack(alignment: .trailing, spacing: 4) {
        // The owner's own messages: a soft slate bubble (neutral, not the AI indigo) so they read apart from replies.
        Text(t).font(Theme.Font.bodyLarge).foregroundStyle(Theme.ink).textSelection(.enabled)
          .padding(.horizontal, 12).padding(.vertical, 8)
          .background(Theme.surface3, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          .frame(maxWidth: 520, alignment: .trailing)
        if chat.failed.contains(id) {
          HStack(spacing: 6) {
            Text("No reply").font(Theme.Font.caption).foregroundStyle(Theme.muted)
            Button("Retry") { retry(id) }.buttonStyle(.ds(.secondary, size: .small)).disabled(runner.busy)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .trailing)
    case .coach(let id, let t):
      // Coach's face beside every reply, like a profile picture.
      HStack(alignment: .top, spacing: 10) {
        CoachMark(size: 24).accessibilityLabel("Coach")
        VStack(alignment: .leading, spacing: 6) {
          Self.reply(t).foregroundStyle(Theme.ink).textSelection(.enabled)
          if let pages = chat.sources[id] { CoachSources(pages: pages) }
        }.padding(.top, 2)
      }
    case .plan(let id, let plan):
      CoachChangeSetCard(plan: plan, discard: { remove(id) }) {
        env.proposeCoachPlan(plan)
        reviewing = store.pendingChangeSet?.id
        remove(id)
      }
    case .catchUp(let id):
      CoachCatchUpCard(close: { remove(id) })
    case .tasks(let id, let drafts):
      draftCard(title: "\(drafts.count) task drafts", lines: drafts.map { "\($0.title), " + TimeFormat.duration(minutes: $0.estimateMinutes) },
                keep: "Add tasks", id: id) { store.mutate { $0.tasks += drafts } }
    case .milestones(let id, let drafts):
      draftCard(title: drafts.count == 1 ? "1 milestone" : "\(drafts.count) milestones", lines: drafts.flatMap { m in
        [m.milestone.title] + m.tasks.map { "   \($0.title), " + TimeFormat.duration(minutes: $0.estimateMinutes) }
      }, keep: "Add milestones", id: id) {
        // One undo step for the whole card.
        store.mutate { d in
          d.milestones += drafts.map(\.milestone)
          d.tasks += drafts.flatMap(\.tasks)
        }
      }
    case .review(let id, let summary, let recs):
      draftCard(title: "Weekly review draft", lines: [summary] + recs.map { $0 }, keep: "Open weekly review", id: id) {
        env.sheet = .weekly
      }
    }
  }

  private func draftCard(title: String, lines: [String], keep: String, id: UUID, action: @escaping () -> Void) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        CoachMark()
        Text(title).font(Theme.Font.uiStrong)
        Spacer()
        Button("Discard") { remove(id) }.buttonStyle(.ds(.ghost, size: .small))
        Button(keep) { action(); remove(id) }.buttonStyle(.ds(.accent, size: .small))
      }
      ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element).font(Theme.Font.body).foregroundStyle(Theme.ink2) }
    }
    .padding(12)
    .background(Theme.suggestedFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.suggestedLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
  }

  private var noteEditor: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack { CoachMark(); Text("Tasks from a note with Coach").font(Theme.Font.title); Spacer(); IconButton("xmark", label: "Close", size: 24) { noteSheet = false } }
      TextEditor(text: $note).font(Theme.Font.ui).frame(height: 220)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line2))
      HStack {
        Spacer()
        Button("Cancel") { noteSheet = false }.buttonStyle(.ds(.secondary))
        Button("Draft tasks") {
          noteSheet = false
          let text = note
          let chat = self.chat
          guard !runner.busy else { return }
          chat.tab = .chat
          note = ""
          runner.prepare(.brainDump, env: env, words: text, completion: chat.start { r in
            chat.items.append(.tasks(UUID(), r.drafts))
          })
        }.buttonStyle(.ds(.accent)).disabled(runner.busy || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(22).frame(width: 520).onExitCommand { noteSheet = false }
  }

  /// Bug 1: an empty or no-op result says "Nothing to change" and leaves no card behind.
  private func appendPlan(_ plan: ChangeSet?, message: String) { chat.appendPlan(plan, message: message, whole: true, env: env) }

  private func remove(_ id: UUID) { chat.remove(id) }

  private func consumePending() {
    if !runner.busy, let asked = proactive.pendingAsk {
      proactive.pendingAsk = nil
      converse(asked.shown, question: asked.question, facts: asked.facts)
    }
    if !runner.busy, let request = proactive.pendingTaskUnblock {
      proactive.pendingTaskUnblock = nil
      let task = store.task(request.taskID)
      let facts = task.map {
        [CoachFact(text: "The task the user chose is “" + $0.title + "”.",
          plainText: "The user chose one task.", goalIDs: $0.goalId.map { [$0] } ?? [], taskIDs: [$0.id])]
      } ?? []
      let question = "I’m stuck on the task I selected. The obstacle is \(request.cause.lowercased()). Suggest two small first steps."
      converse(question, question: question, facts: facts)
    }
    if !runner.busy, let id = proactive.pendingBreakdown {
      proactive.pendingBreakdown = nil
      breakDown(id)
    }
    if !runner.busy, let q = proactive.pendingQuestion {
      proactive.pendingQuestion = nil
      ask(q)
    }
    if !runner.busy, let n = proactive.pendingNudge {
      proactive.pendingNudge = nil
      askAbout(n)
    }
    // Asked while a reply is on its way: it waits its turn instead of being dropped.
    if let c = proactive.pendingCapability, !runner.busy || Self.instant.contains(c) {
      proactive.pendingCapability = nil
      if c == .breakDownGoal, let g = store.goals.first(where: { !$0.isPrivate }) { run(c, goal: g.id) } else { run(c) }
    }
  }

  /// The task goes along as a fact, so the gateway decides whether its title may be sent.
  private func breakDown(_ id: UUID) {
    guard let task = store.task(id), CoachBreakdown.offered(task, store) else { return }
    let fact = CoachFact(text: "The task the user chose is “" + task.title + "”.", plainText: "The user chose one task.",
                         goalIDs: task.goalId.map { [$0] } ?? [], taskIDs: [task.id])
    converse("Break down “\(task.title)”", question: CoachBreakdown.question, facts: [fact])
  }

  /// Made on the device, so they never wait for a reply.
  private static let instant: Set<CoachCapability> = [.catchUp, .tasksFromNote, .replanDay]

  private func run(_ c: CoachCapability, goal: UUID? = nil) {
    // Captured directly (not through the view) so a reply that lands after a tab switch still reaches the thread.
    let chat = self.chat, runner = self.runner
    if c != .tasksFromNote { chat.tab = .chat }
    let day = env.calendar.startOfDay(for: AppClock.now)
    let week = DateInterval(start: day, end: env.calendar.date(byAdding: .day, value: 7, to: day)!)
    // One request at a time: a new one would orphan the reply still on its way.
    if runner.busy && !Self.instant.contains(c) { return }
    switch c {
    case .catchUp:
      guard aiOn else { catchUp = true; return }
      // One catch-up at a time, always the newest message.
      chat.items.removeAll { if case .catchUp = $0 { true } else { false } }
      chat.appendLocal([.catchUp(UUID())])
    case .tasksFromNote: noteSheet = true
    case .breakDownGoal:
      runner.prepare(.breakDownGoal, env: env, goalID: goal, completion: chat.start { [chat] r in
        chat.items += [.coach(UUID(), r.message), .milestones(UUID(), r.milestones)]
      })
    case .weeklyReview:
      runner.prepare(.weeklyReviewSummary, env: env, interval: DateInterval(start: env.calendar.date(byAdding: .day, value: -7, to: day)!, end: AppClock.now), completion: chat.start { r in
        chat.items.append(.review(UUID(), r.message, r.recommendations))
        if let plan = CoachPlanHygiene.effective(r.changeSet) { chat.place(plan, env: env) }
      })
    case .replanDay:
      // Replan is deterministic with AI on or off: missed blocks go to the earliest free slot from now.
      chat.replanOffline(env)
    case .planWeek, .suggestFocus:
      let prepare = {
        runner.prepare(c.skill, env: env, interval: week, completion: chat.start { r in
          chat.appendPlan(r.changeSet, message: r.message, whole: c == .planWeek, env: env)
        })
      }
      if c == .planWeek { env.withWeekPreferences(prepare) } else { prepare() }
    case .missedToday:
      converse(
        c.asked,
        question: "Which of today’s planned blocks and tasks did I miss? Name what matters most to recover today and propose when, using the offered slots.")
    case .moveMissed:
      let s = CoachProactive.shared.catchUp(env)
      let facts = s.facts(data: env.store.data, now: AppClock.now) + CoachProactive.shared.nudges(env).map(\.fact)
      guard !runner.busy else { return }
      chat.items.append(.user(UUID(), c.asked))
      runner.prepare(.catchUp, env: env, facts: facts, interval: week, completion: chat.start { r in
        chat.appendPlan(r.changeSet, message: r.message, env: env)
      })
    case .recoverWeek:
      converse(
        c.asked,
        question: "I’ve fallen behind. Rebuild the rest of this week around the work I missed: keep deadlines and my Top Thing, drop or defer what can wait, and propose the moves using the offered slots.")
    }
  }

  /// Talks a nudge through. The coach receives a generic question plus the nudge's fact, which the gateway sends
  /// with titles or as plain text per sharing settings. The thread keeps the title-free `plainText`, so later
  /// turns (sent as history) never carry a title the gateway would have withheld.
  private func askAbout(_ nudge: Nudge) {
    converse(nudge.fact.plainText, question: "Help me act on this Coach note. Suggest the smallest concrete next step.", facts: [nudge.fact])
  }

  /// Suggestions › "Suggest changes with Coach": the ideas so far go along, the answer lands in the chat.
  private func suggestChanges(_ ideas: [InsightStats.Recommendation]) {
    let words = "Look at my goals' pace, planned vs actual hours and focus patterns. Give three short, specific next actions for the coming week. Rule-based ideas so far: "
      + ideas.filter { !$0.touchesPrivate }.map { $0.title + " (" + $0.detail + ")" }.joined(separator: "; ")
    converse("Suggest changes for this week", question: words)
  }

  /// "Chat about this" on a suggestion.
  private func talk(_ s: CoachSuggestion) {
    if let nudge = s.nudge { return askAbout(nudge) }
    let fact = CoachFact(text: s.title + ": " + s.detail, plainText: "One suggestion for this week.",
                         goalIDs: s.goalID.map { [$0] } ?? [], taskIDs: s.taskID.map { [$0] } ?? [])
    converse(fact.plainText, question: "Help me act on this Coach note. Suggest the smallest concrete next step.", facts: [fact])
  }

  /// The input, the starters and "/plan-today": the question shows in the thread at once.
  private func ask(_ text: String) {
    let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !question.isEmpty, !runner.busy else { return }
    converse(question, question: question)
  }

  private func retry(_ id: UUID) {
    guard let r = chat.retries[id], !runner.busy else { return }
    converse(r.shown, question: r.question, facts: r.facts, retryOf: id)
  }

  private func converse(_ shown: String, question: String, facts: [CoachFact] = [], retryOf: UUID? = nil, coachDraft: Bool = false) {
    chat.converse(shown, question: question, facts: facts, retryOf: retryOf, coachDraft: coachDraft, env: env)
  }
}

/// The pages behind an answer that searched the web, to open and check.
struct CoachSources: View {
  let pages: [URL]
  var body: some View {
    if pages.isEmpty {
      Text("No web pages used").font(Theme.Font.ui).foregroundStyle(Theme.muted)
    } else {
      HStack(spacing: 10) {
        Image(systemName: "globe").foregroundStyle(Theme.muted)
        ForEach(pages, id: \.self) { page in
          Link(Self.name(page), destination: page).help(page.absoluteString).lineLimit(1)
        }
      }.font(Theme.Font.ui)
    }
  }
  static func name(_ url: URL) -> String {
    let host = url.host ?? url.absoluteString
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }
}

/// The message field. It holds its own text, so typing never redraws the page around it.
private struct CoachInputBar: View {
  @ObservedObject var runner: CoachRunner
  let stop: () -> Void
  let history: Int
  let command: (CoachCommand, UUID?, String) -> Void
  let send: (String) -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var words = ""
  @State private var showingSharing = false
  @State private var highlighted = 0
  /// Esc hides the list until the words change.
  @State private var listClosed = false
  @FocusState private var focused: Bool

  private var rows: [CoachCommandRow]? { runner.busy || listClosed ? nil : CoachCommandRow.rows(for: words, store: store) }
  private var empty: Bool { words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    HStack(spacing: 10) {
      TextField("Ask about your week, or type / for commands", text: $words).textFieldStyle(.plain).font(Theme.Font.bodyLarge).onSubmit(submit)
        .focused($focused)
        .onChange(of: words) { highlighted = 0; listClosed = false }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.tab) { complete() }
        .onKeyPress(.escape) {
          guard rows != nil else { return .ignored }
          listClosed = true
          return .handled
        }
        .accessibilityLabel("Message to Coach")
      if scope.web && !runner.busy {
        Button {
          var next = scope
          next.web = false
          runner.choose(next, for: words)
        } label: {
          Label("Web", systemImage: "globe").font(Theme.Font.uiMedium).foregroundStyle(Theme.accent)
        }
        .buttonStyle(.plain).help("Coach will search the web for this message. Click to turn it off.")
        .accessibilityLabel("Web search is on for this message").accessibilityHint("Turns it off")
      }
      IconButton("slider.horizontal.3", label: "Choose what Coach sees", size: 26) { showingSharing.toggle() }
        .disabled(runner.busy)
        .popover(isPresented: $showingSharing, arrowEdge: .top) {
          // As tall as its buttons need. Only a very long list of goals scrolls.
          ViewThatFits(in: .vertical) {
            sharing
            ScrollView { sharing }
          }
          .frame(width: 390).frame(maxHeight: 560).fixedSize(horizontal: false, vertical: true)
          .doBearAppearance()
        }
      if runner.busy {
        Button(action: stop) { Image(systemName: "stop.circle.fill").font(.title2) }
          .buttonStyle(.plain).foregroundStyle(Theme.primaryFill).accessibilityLabel("Stop").help("Stop reply")
      } else {
        Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
          .buttonStyle(.plain).foregroundStyle(empty ? Theme.faint : Theme.primaryFill).accessibilityLabel("Send").help("Send message")
          .disabled(empty)
      }
    }
    .padding(12)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.line2))
    .overlay(alignment: .top) {
      // The guide sits on a view that is always there: on the list itself it is ignored and the list covers the field.
      ZStack { if let rows { CoachCommandMenu(rows: rows, highlighted: highlighted, run: choose) } }
        .alignmentGuide(.top) { $0[.bottom] + 6 }
    }
  }

  private func move(_ step: Int) -> KeyPress.Result {
    guard let rows, !rows.isEmpty else { return .ignored }
    highlighted = (highlighted + step + rows.count) % rows.count
    return .handled
  }

  /// Tab writes the command out, ready for more words.
  private func complete() -> KeyPress.Result {
    guard let rows, rows.indices.contains(highlighted) else { return .ignored }
    guard rows[highlighted].target == nil else { return .ignored }
    words = rows[highlighted].command.name + " "
    return .handled
  }

  private func choose(_ row: CoachCommandRow) {
    if row.command.picks && row.target == nil {
      words = row.command.name + " "
      focused = true
      return
    }
    words = ""
    command(row.command, row.target, "")
  }

  private var scope: CoachScope { runner.chosenChatScope(for: words, env: env) }

  private var sharing: some View {
    CoachScopePicker(scope: scope, workdayOnly: ChatIntent.isDayPlanRequest(words), historyCount: history) {
      runner.choose($0, for: words)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
  }

  private func submit() {
    guard !empty, !runner.busy else { return }
    // A list with nothing in it means a mistyped command, so nothing is sent.
    if let rows = CoachCommandRow.rows(for: words, store: store) {
      listClosed = false
      if rows.indices.contains(highlighted) { choose(rows[highlighted]) }
      focused = true
      return
    }
    if case .command(let c, let extra) = CoachCommand.read(words), !c.picks {
      words = ""
      return command(c, nil, extra)
    }
    let text = words
    words = ""
    send(text)
  }
}

/// Something waiting for its turn starts once a reply has landed.
private struct WhenCoachIsFree: ViewModifier {
  @ObservedObject var runner: CoachRunner
  let action: () -> Void
  func body(content: Content) -> some View { content.onChange(of: runner.busy) { _, busy in if !busy { action() } } }
}

/// Re-renders the coach body when the conversation or its runner publishes.
private struct CoachThread<Content: View>: View {
  @ObservedObject var chat: CoachConversation
  @ObservedObject private var runner: CoachRunner
  let content: () -> Content
  init(chat: CoachConversation, @ViewBuilder content: @escaping () -> Content) {
    self.chat = chat
    runner = chat.runner
    self.content = content
  }
  var body: some View { content() }
}
