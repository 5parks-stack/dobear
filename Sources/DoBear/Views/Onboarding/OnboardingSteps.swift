import DoBearAI
import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI
import UniformTypeIdentifiers

// Chapters 1–4: start (first time or new season), big picture, questions, your week.
extension OnboardingPage {

  // MARK: Start · first time

  var welcome: some View {
    VStack(alignment: .leading, spacing: 34) {
      VStack(alignment: .leading, spacing: 10) {
        OBLineField(placeholder: "Your name", text: store.binding(\.userName), size: 30, weight: .medium)
          .frame(maxWidth: 640)
      }.reveal(2)
      seasonLength.reveal(3)
    }
  }

  // MARK: Start · new season

  var carryOver: some View {
    VStack(alignment: .leading, spacing: 30) {
      VStack(alignment: .leading, spacing: 10) {
        OBLineField(placeholder: "Season 2", text: $flow.journey.seasonTitle, size: 26, weight: .medium).frame(maxWidth: 640)
      }.reveal(2)
      if !j.carry.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          OBLabel(text: "Last season")
          VStack(spacing: 0) {
            ForEach(Array(j.carry.enumerated()), id: \.element.id) { i, c in
              HStack(spacing: 12) {
                Circle().fill(Theme.goal(c.colour).solid).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                  Text(c.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 12)
                OBSegmented(values: CarryChoice.Action.allCases, selection: Binding(
                  get: { flow.journey.carry[i].action }, set: { flow.journey.carry[i].action = $0 })) {
                  switch $0 { case .keep: "Keep going"; case .finish: "Done"; case .leave: "Let go" }
                }
              }
              .padding(.horizontal, 16).frame(minHeight: 56)
              if i < j.carry.count - 1 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 37) }
            }
          }
          .background(RoundedRectangle(cornerRadius: OB.radius, style: .continuous).fill(Theme.surface))
          .overlay(RoundedRectangle(cornerRadius: OB.radius, style: .continuous).strokeBorder(Theme.line))
        }.frame(maxWidth: 640).reveal(3)
      }
      VStack(alignment: .leading, spacing: 8) {
        OBToggleRow(title: "Habits", isOn: $flow.journey.keepHabits)
        OBToggleRow(title: "Hours and blocking", isOn: $flow.journey.keepSetup)
      }.frame(maxWidth: 640).reveal(4)
      seasonLength.reveal(5)
    }
  }

  // MARK: Season length and start

  var seasonLength: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(spacing: 10) {
        lengthCard(weeks: 12, badge: "suggested", selected: !j.customWeeks && j.weeks == 12) {
          flow.journey.customWeeks = false; flow.journey.weeks = 12
        }
        lengthCard(weeks: 6, badge: nil, selected: !j.customWeeks && j.weeks == 6) {
          flow.journey.customWeeks = false; flow.journey.weeks = 6
        }
        customCard
      }
      .frame(maxWidth: 640)
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          ForEach(startOptions, id: \.0) { label, date in
            Button(label) { withAnimation(OB.quick) { flow.journey.start = date } }
              .buttonStyle(OBChipStyle(selected: AppCalendar.current.isDate(j.start, inSameDayAs: date)))
          }
          let custom = !startOptions.contains { AppCalendar.current.isDate(j.start, inSameDayAs: $0.1) }
          DatePicker("", selection: Binding(get: { j.start }, set: { flow.journey.start = AppCalendar.current.startOfDay(for: $0) }),
                     displayedComponents: .date)
            .labelsHidden().datePickerStyle(.compact).fixedSize()
            .padding(.horizontal, 8).frame(height: 32)
            .background(Capsule().fill(custom ? Theme.ink.opacity(0.08) : Theme.surface))
            .overlay(Capsule().strokeBorder(custom ? Theme.ink : Theme.line, lineWidth: custom ? 1.5 : 1))
            .accessibilityLabel("Start date")
        }
        HStack(spacing: 6) {
          Text(TimeFormat.weekdayDate(j.start))
          Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
          Text(TimeFormat.weekdayDate(j.lastDay))
        }
        .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(Theme.ink2).padding(.top, 2)
        .contentTransition(.numericText())
      }
    }
  }

  var startOptions: [(String, Date)] {
    let cal = AppCalendar.current
    let today = cal.startOfDay(for: AppCalendar.today(now: AppClock.now))
    let monday = cal.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? today
    let month = cal.date(from: cal.dateComponents([.year, .month], from: cal.date(byAdding: .month, value: 1, to: today)!))!
    var out = [("Today", today), ("Next Monday", monday), (TimeFormat.longDate(month), month)]
    if flow.isNewSeason, let after = flow.afterLastSeason, after > today, !out.contains(where: { cal.isDate($0.1, inSameDayAs: after) }) {
      out.insert(("After this season", after), at: 1)
    }
    return out
  }

  func lengthCard(weeks: Int, badge: String?, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: { withAnimation(OB.spring) { action() } }) {
      OBCard(selected: selected, hoverable: true, padding: 16) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .top) {
            Text("\(weeks)").font(.system(size: 38, weight: .semibold)).tracking(-1.4).monospacedDigit()
            Spacer()
            selectionDot(selected)
          }
          HStack(spacing: 6) {
            Text("weeks").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
            if let badge {
              Text("· \(badge)").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
          }
        }
      }
    }.buttonStyle(OBPressStyle())
  }

  var customCard: some View {
    let selected = j.customWeeks
    return OBCard(selected: selected, hoverable: true, padding: 16) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .top) {
          Text(selected ? "\(j.weeks)" : "–").font(.system(size: 38, weight: .semibold)).tracking(-1.4).monospacedDigit()
            .contentTransition(.numericText())
          Spacer()
          if selected {
            VStack(spacing: 3) {
              stepButton("plus") { flow.journey.weeks = min(26, j.weeks + 1) }.disabled(j.weeks >= 26)
              stepButton("minus") { flow.journey.weeks = max(2, j.weeks - 1) }.disabled(j.weeks <= 2)
            }
          } else { selectionDot(false) }
        }
        Text(selected ? "weeks" : "Custom").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture {
      guard !selected else { return }   // a click just beside + or − must not change the length
      withAnimation(OB.spring) { flow.journey.customWeeks = true; if j.weeks == 12 || j.weeks == 6 { flow.journey.weeks = 8 } } }
    .pointerStyle(.link)
  }

  func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
    Button { withAnimation(OB.quick) { action() } } label: {
      Image(systemName: symbol).font(.system(size: 9, weight: .bold)).frame(width: 22, height: 16)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surface2))
    }
    .buttonStyle(OBPressStyle()).accessibilityLabel(symbol == "plus" ? "More weeks" : "Fewer weeks").help(symbol == "plus" ? "More weeks" : "Fewer weeks")
  }

  func selectionDot(_ on: Bool) -> some View {
    ZStack {
      Circle().strokeBorder(on ? Theme.ink : Theme.line2, lineWidth: 1.5)
      if on { Circle().fill(Theme.ink).padding(4).transition(.scale.combined(with: .opacity)) }
    }.frame(width: 18, height: 18)
  }

  // MARK: Big picture

  var dream: some View {
    VStack(alignment: .leading, spacing: 22) {
      coachPicker.reveal(3)
      VStack(alignment: .leading, spacing: 14) {
        ZStack(alignment: .topLeading) {
          if j.ramble.isEmpty {
            Text("One goal per line, for example:\nPass my exams\nRun a 10k")
              .font(.system(size: 17)).foregroundStyle(Theme.faint).padding(.horizontal, 5).padding(.top, 1)
              .allowsHitTesting(false)
          }
          TextEditor(text: $flow.journey.ramble)
            .font(.system(size: 17)).lineSpacing(5).foregroundStyle(Theme.ink)
            .scrollContentBackground(.hidden).scrollIndicators(.never).focusEffectDisabled()
        }
        .padding(18).padding(.bottom, 44)
        .frame(height: 200)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(dictation.isListening ? Theme.today.opacity(0.5) : Theme.line))
        .overlay(alignment: .bottomLeading) {
          HStack(spacing: 10) {
            micButton
            if dictation.isListening {
              HStack(spacing: 6) { Circle().fill(Theme.today).frame(width: 6, height: 6); Text("Listening…") }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink2).transition(.opacity)
            } else if let error = dictation.error {
              Text(error).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            goalCount
          }.padding(14)
        }
        Text("Press Return to start a new line. Each line becomes its own goal.").font(.system(size: 13)).foregroundStyle(Theme.muted)
      }.reveal(4)
    }
    .frame(maxWidth: 640)
    .onDisappear { dictation.cancel() }
  }

  /// How many goals the lines make so far.
  @ViewBuilder private var goalCount: some View {
    let n = JourneyFallbacks.goals(from: j.ramble).count
    if n > 0 {
      Text(n == 1 ? "1 goal" : "\(n) goals").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Theme.muted)
        .contentTransition(.numericText())
    }
  }

  /// Who helps plan: three coaches or none, in one compact row.
  var coachPicker: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        ForEach(AIProviderKind.allCases, id: \.self) { kind in
          let on = j.coachChosen && store.settings.ai.enabled && store.settings.ai.provider == kind
          Button {
            withAnimation(OB.spring) {
              store.updateSettings { $0.ai.enabled = true; $0.ai.provider = kind; $0.ai.providerChosen = true }
              flow.journey.coachChosen = true
            }
          } label: {
            HStack(spacing: 8) {
              ProviderMark(provider: kind).frame(width: 16, height: 16).saturation(on ? 1 : 0).opacity(on ? 1 : 0.7)
              Text(kind.displayName)


            }
          }.buttonStyle(OBChipStyle(selected: on)).setupHint("\(kind.displayName) · \(kind.setupRequirement)")
        }
        Button {
          withAnimation(OB.spring) { store.updateSettings { $0.ai.enabled = false }; flow.journey.coachChosen = true }
        } label: { Text("No AI") }
          .buttonStyle(OBChipStyle(selected: j.coachChosen && !store.settings.ai.enabled))
      }
    }
  }

  var micButton: some View {
    Button {
      dictation.toggle { text in
        let current = flow.journey.ramble.trimmingCharacters(in: .whitespacesAndNewlines)
        flow.journey.ramble = current.isEmpty ? text : current + (current.hasSuffix(".") ? " " : ". ") + text
      }
    } label: {
      Image(systemName: dictation.isListening ? "stop.fill" : "mic.fill")
        .font(.system(size: 13, weight: .semibold)).foregroundStyle(dictation.isListening ? .white : Theme.ink)
        .frame(width: 34, height: 34)
        .background(Circle().fill(dictation.isListening ? Theme.today : Theme.surface2))
    }
    .buttonStyle(OBPressStyle()).accessibilityLabel(dictation.isListening ? "Stop dictation" : "Dictate")
    .disabled(dictation.busy)
  }

  // MARK: Questions

  var questions: some View {
    VStack(alignment: .leading, spacing: 30) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          OBLabel(text: "Most important first")
          Spacer()
          if flow.aiOn {
            Button { flow.scan(force: true) } label: { Text("Re-read") }
              .buttonStyle(OBChipStyle())
          }
        }
        VStack(spacing: 6) {
          ForEach(Array(j.goals.enumerated()), id: \.element.id) { i, g in rankRow(g, rank: i) }
        }
        Button { withAnimation(OB.spring) { flow.journey.goals.append(DraftGoal(colour: flow.freeColour(in: j.goals))); flow.rankPriorities() } } label: {
          HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 10, weight: .bold)); Text("Add a goal") }
        }.buttonStyle(OBChipStyle()).padding(.top, 2)
      }.reveal(2)
      OBCard {
        VStack(alignment: .leading, spacing: 10) {
          Text("Letter style").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
          FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(LetterTone.allCases, id: \.self) { tone in
              Button(tone.choice) {
                flow.journey.letterTone = j.letterTone == tone ? nil : tone
                if j.planned && !flow.letterEdited { flow.writeLetter(nil) }
              }.buttonStyle(OBChipStyle(selected: j.letterTone == tone))
                .setupHint("Optional. Coach picks if you don’t.")
            }
          }
        }
      }
      if !j.questions.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          VStack(alignment: .leading, spacing: 3) {
            OBLabel(text: "Quick questions")
            Text("Optional. Your answers go into the milestones and tasks on the next pages.").font(.system(size: 13)).foregroundStyle(Theme.muted)
          }
          ForEach(Array(j.questions.enumerated()), id: \.element.prompt) { i, q in questionCard(q).reveal(3 + i) }
        }
      }
      // Asked before the plan is drafted, so the plan keeps to it.
      MoreOptions(startOpen: flow.notDoing.wrappedValue.isEmpty == false || j.notDoing != nil) {
        notDoingCard
      }.reveal(4 + j.questions.count)
    }
    .frame(maxWidth: 640)
  }

  /// The same card as the questions above it.
  private var notDoingCard: some View {
    OBCard(padding: 16) {
      VStack(alignment: .leading, spacing: 10) {
        Text("What are you not doing this season?").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
        LinesField(placeholder: "One per line, for example:\nNew side projects", text: flow.notDoing)
      }
    }
  }

  func rankRow(_ g: DraftGoal, rank: Int) -> some View {
    let b = goalBinding(g.id)
    let musts = j.goals.filter { $0.priority == .must && !$0.isSupportArea }.count
    return HStack(spacing: 12) {
      Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.faint)
      Text("\(rank + 1)").font(.system(size: 13, weight: .bold)).monospacedDigit().foregroundStyle(Theme.goal(g.colour).text)
        .frame(width: 24, height: 24).background(Circle().fill(Theme.goal(g.colour).surface))
      OBInlineField(placeholder: "Goal", text: b.title, size: 15, weight: .semibold)
      Spacer(minLength: 8)
      if g.isCarried { tag("Carried over") }
      if !g.isSupportArea { tag(g.priority == .must ? "Core" : "Secondary", strong: g.priority == .must && musts > 0)
          .setupHint(g.priority == .must ? "A top priority. Move goals up or down to change their order." : "A lower priority when time is limited.") }
      VStack(spacing: 2) {
        arrow("chevron.up", disabled: rank == 0) { flow.moveGoal(g.id, to: rank - 1) }
        arrow("chevron.down", disabled: rank == j.goals.count - 1) { flow.moveGoal(g.id, to: rank + 1) }
      }
      Button { withAnimation(OB.spring) { flow.removeGoal(g.id) } } label: {
        Image(systemName: "xmark").font(Theme.Font.inlineClose).frame(width: 20, height: 20)
      }.buttonStyle(OBQuietStyle(color: Theme.faint)).accessibilityLabel("Remove")
    }
    .padding(.horizontal, 12).frame(minHeight: 50)
    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(dragging == g.id ? Theme.surface2 : Theme.surface))
    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.line))
    .contentShape(Rectangle())
    .draggable(g.id.uuidString) {
      Text(g.title).font(.system(size: 14, weight: .semibold)).padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface)).onAppear { dragging = g.id }
    }
    .dropDestination(for: String.self) { items, _ in
      guard let raw = items.first, let id = UUID(uuidString: raw), id != g.id else { dragging = nil; return false }
      withAnimation(OB.spring) { flow.moveGoal(id, to: rank) }
      dragging = nil
      return true
    }
    .animation(OB.spring, value: j.goals.map(\.id))
  }

  func arrow(_ symbol: String, disabled: Bool, action: @escaping () -> Void) -> some View {
    Button { withAnimation(OB.spring) { action() } } label: {
      Image(systemName: symbol).font(Theme.Font.chevron).foregroundStyle(Theme.muted).frame(width: 18, height: 12)
    }.buttonStyle(OBPressStyle()).disabled(disabled).opacity(disabled ? 0.3 : 1)
      .accessibilityLabel(symbol == "chevron.up" ? "Move up" : "Move down")
  }

  func tag(_ text: String, strong: Bool = false) -> some View {
    Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(strong ? Theme.surface : Theme.ink2)
      .padding(.horizontal, 8).frame(height: 22).background(Capsule().fill(strong ? Theme.primaryFill : Theme.surface2))
  }

  func questionCard(_ q: InterviewQuestion) -> some View {
    let colour = j.goals.first { $0.title == q.goal }.map { Theme.goal($0.colour) }
    return OBCard(padding: 16) {
      VStack(alignment: .leading, spacing: 10) {
        if let goal = q.goal, let colour {
          HStack(spacing: 6) {
            Circle().fill(colour.solid).frame(width: 6, height: 6)
            Text(goal).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted).lineLimit(1)
          }
        }
        Text(q.shownPrompt).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        if !q.options.isEmpty {
          FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(q.options, id: \.self) { option in
              Button(option) {
                withAnimation(OB.quick) { flow.journey.choices[q.prompt] = j.choices[q.prompt] == option ? nil : option }
              }.buttonStyle(OBChipStyle(selected: j.choices[q.prompt] == option))
            }
          }
        }
        OBInlineField(placeholder: q.placeholder, text: Binding(
          get: { flow.journey.notes[q.prompt] ?? "" }, set: { flow.journey.notes[q.prompt] = $0 }), size: 14)
          .padding(.horizontal, 12).padding(.vertical, 9)
          .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.canvas))
      }
    }
  }

  // MARK: Your week

  var week: some View {
    VStack(alignment: .leading, spacing: 26) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 6) {
          ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
            let on = store.settings.planner.workDays.contains(day)
            Button {
              withAnimation(OB.quick) {
                store.updateSettings { s in if on { s.planner.workDays.remove(day) } else { s.planner.workDays.insert(day) } }
                flow.measureFreeTime()
              }
            } label: {
              Text(AppCalendar.current.veryShortWeekdaySymbols[day - 1]).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(on ? Theme.ink : Theme.muted).frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? Theme.ink.opacity(0.07) : Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? Theme.ink.opacity(0.55) : Theme.line, lineWidth: on ? 1.5 : 1))
            }.buttonStyle(HoverRowStyle()).setupHint("\(AppCalendar.current.weekdaySymbols[day - 1]) · \(on ? "Available for planning" : "Day off")")
          }
          Spacer(minLength: 16)
          freeReadout
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) { timeCards }
          VStack(spacing: 10) { timeCards }
        }
        if store.settings.planner.hours.isOvernight {
          FormRow("Count hours after midnight as the day before") {
            DSSwitch(isOn: Binding(get: { store.settings.planner.lateHoursCountForPreviousDay ?? Defaults.lateHoursCountForPreviousDay },
              set: { on in store.updateSettings { $0.planner.lateHoursCountForPreviousDay = on } }))
          }
        }
        OutsideWorkSwitch()
        WeekdayEditor()
        dayRibbon.setupHint("Darker = focus hours.")
      }.frame(maxWidth: 640).reveal(2)
      commitments.frame(maxWidth: 640).reveal(3)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          permissionTile(symbol: "calendar", title: "Calendar", state: flow.calendarShown) { Task { await flow.connectCalendar() } }
            .setupHint("Reads busy times. Writes to one calendar: DoBear, unless you pick another.")
          permissionTile(symbol: "checklist", title: "Reminders", state: flow.remindersShown) { Task { await flow.connectReminders() } }
            .setupHint("Syncs tasks with Apple Reminders.")
        }
        NotificationsTile()
        if flow.calendarShown == .granted { calendarPicker }
        if flow.remindersShown == .granted && !flow.lists.isEmpty {
          HStack {
            Text("Sync tasks with").setupHint("Both ways: this list’s reminders come in, and your DoBear tasks go out to it.").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
            Spacer()
            Picker("Reminders list", selection: Binding<String?>(
              get: { store.settings.syncReminders ? (store.settings.remindersListId ?? "") : nil },
              set: { id in
                store.updateSettings {
                  $0.syncReminders = id != nil
                  $0.remindersListId = id == "" ? nil : id
                }
                flow.journey.remindersChoiceMade = true
              })) {
              if store.settings.syncReminders && store.settings.remindersListId == nil { Text("Choose a list").tag(String?.some("")) }
              Text("Don’t sync").tag(String?.none)
              ForEach(flow.lists.filter(\.isWritable)) { Text($0.title + ($0.id == flow.defaultList ? " (your default)" : "")).tag(String?.some($0.id)) }
            }.dsMenu().setupHint("Pick the Reminders list to sync with your tasks, or turn sync off.")
          }
          .padding(.horizontal, 14).frame(height: 42)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.canvas))
        }
      }.frame(maxWidth: 640).reveal(3)
      VStack(alignment: .leading, spacing: 10) {
        Text("How should week one look?").font(.system(size: 16, weight: .semibold))
        VStack(spacing: 0) { MealEditor() }
          .onChange(of: store.settings.planner.meals) { flow.measureFreeTime() }
          .onChange(of: store.settings.planner.avoidsMeals) { flow.measureFreeTime() }
        ForEach(j.focusGoals) { goal in
          weekPreferences(goal)
        }
      }.reveal(4)
      distractions.reveal(5)
    }
    .onChange(of: store.settings.planner.hours) { flow.measureFreeTime() }
    // The calendar is read in the background, so its events arrive after it is connected.
    .onChange(of: env.events) { flow.measureFreeTime() }
  }

  /// School, a job or anything else at set times. Kept clear, and added as a support area.
  var commitments: some View {
    let list = j.commitments ?? []
    return VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Any other commitments?").font(.system(size: 16, weight: .semibold))
        Text("DoBear keeps these times clear and adds each one as a support area.").font(.system(size: 13)).foregroundStyle(Theme.muted)
      }
      ForEach(list) { c in commitmentCard(c) }
      HStack(spacing: 8) {
        ForEach(["School", "College", "Job"].filter { name in !list.contains { $0.title == name } }, id: \.self) { name in
          Button { withAnimation(OB.spring) { flow.addCommitment(name) } } label: {
            HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 10, weight: .bold)); Text(name) }
          }.buttonStyle(OBChipStyle())
        }
        Button { withAnimation(OB.spring) { flow.addCommitment("") } } label: {
          HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 10, weight: .bold)); Text("Something else") }
        }.buttonStyle(OBChipStyle())
      }
    }
  }

  private func commitmentCard(_ c: Commitment) -> some View {
    func change(_ edit: (inout Commitment) -> Void) {
      var new = flow.journey.commitments?.first { $0.id == c.id } ?? c
      edit(&new)
      flow.setCommitment(new)
    }
    return OBCard(padding: 14) {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          OBInlineField(placeholder: "Name", text: Binding(get: { c.title }, set: { v in change { $0.title = v } }), size: 14, weight: .semibold)
          TimeMenu(label: "From", minute: Binding(get: { c.startMinute }, set: { v in change { $0.startMinute = v } }))
          Text("to").font(.system(size: 13)).foregroundStyle(Theme.muted)
          TimeMenu(label: "To", minute: Binding(get: { c.endMinute }, set: { v in change { $0.endMinute = v } }))
          Button { withAnimation(OB.spring) { flow.removeCommitment(c.id) } } label: {
            Image(systemName: "xmark").font(Theme.Font.inlineClose).frame(width: 20, height: 20)
          }.buttonStyle(OBQuietStyle(color: Theme.faint)).accessibilityLabel("Remove \(c.title)")
        }
        FlowLayout(spacing: 6, lineSpacing: 6) {
          ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
            Button(AppCalendar.current.shortWeekdaySymbols[day - 1]) {
              change { if !$0.days.insert(day).inserted { $0.days.remove(day) } }
            }.buttonStyle(OBChipStyle(selected: c.days.contains(day)))
          }
        }
      }
    }
  }

  private func weekPreferences(_ goal: DraftGoal) -> some View {
    let b = goalBinding(goal.id)
    let count = goal.weekCount
    return OBCard(padding: 14) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text(goal.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
          Spacer()
          Picker("Preferred time", selection: Binding(get: { goal.timing }, set: { b.wrappedValue.preferredTime = $0 })) {
            ForEach(FirstWeekPlanner.Timing.allCases, id: \.self) { timing in Text(timing.rawValue).tag(timing) }
          }.dsMenu().setupHint("Preferred time of day. Used when free.")
          Picker("How often?", selection: Binding(get: { count }, set: { b.wrappedValue.weekSessions = $0 })) {
            Text("Flexible").tag(0)
            ForEach(1...7, id: \.self) { n in Text(n == 1 ? "1 session" : "\(n) sessions").tag(n) }
          }.dsMenu().setupHint("Days a week. Flexible lets DoBear decide.")
          if count > 0 {
            Picker("How long?", selection: Binding(get: { goal.weekLength }, set: { b.wrappedValue.sessionLength = $0 })) {
              ForEach(Set([15, 20, 30, 40, 45, 50, 60, 75, 90, 120, 150, 180]).union([goal.weekLength]).sorted(), id: \.self) { n in Text(TimeFormat.duration(minutes: n)).tag(n) }
            }.dsMenu().setupHint("Length of each session in week one.")
          }
        }
        if count > 0 {
          Text("Which days?").foregroundStyle(Theme.ink2)
          FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
              let chosen = goal.sessionDays ?? []
              let available = store.settings.planner.workDays.contains(day)
              Button(AppCalendar.current.shortWeekdaySymbols[day - 1]) {
                var days = chosen
                if !days.insert(day).inserted { days.remove(day) }
                b.wrappedValue.sessionDays = days.isEmpty ? nil : days
              }.buttonStyle(OBChipStyle(selected: chosen.contains(day)))
                .disabled(!available && !chosen.contains(day))
                .setupHint(available ? "Leave clear for any day." : "You’re off this day.")
            }
          }
          let note = WeekRhythm.daysNote(sessions: count, picked: goal.sessionDays ?? [], workDays: store.settings.planner.workDays)
          Text(note.text).foregroundStyle(note.short ? Theme.warn : Theme.muted)
        }
      }.font(.system(size: 13))
    }
  }

  var freeReadout: some View {
    VStack(alignment: .trailing, spacing: 0) {
      Text(j.freeHours.map { TimeFormat.duration(hours: $0.rounded()) } ?? "–").font(.system(size: 26, weight: .semibold)).tracking(-0.6).monospacedDigit()
        .contentTransition(.numericText())
      Text("free").font(.system(size: 12)).foregroundStyle(Theme.muted)
    }
  }

  @ViewBuilder var timeCards: some View {
    timeCard("I’m free between", "Tasks go here", start: store.binding(\.planner.hours.startMinute), end: store.binding(\.planner.hours.endMinute))
    timeCard("I focus best between", "Hardest work goes here", start: store.binding(\.planner.deepWorkStartMinute), end: store.binding(\.planner.deepWorkEndMinute))
  }

  func timeCard(_ label: String, _ use: String, start: Binding<Int>, end: Binding<Int>) -> some View {
    OBCard(padding: 14) {
      VStack(alignment: .leading, spacing: 8) {
        Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
        HStack(spacing: 7) {
          timeStepper(start)
          Text("and").font(.system(size: 13)).foregroundStyle(Theme.muted)
          timeStepper(end)
        }
        Text(use).font(.system(size: 12)).foregroundStyle(Theme.muted)
      }
    }
  }

  func timeStepper(_ minute: Binding<Int>) -> some View {
    HStack(spacing: 3) {
      Text(TimeFormat.minuteLabel(minute.wrappedValue)).font(.system(size: 16, weight: .semibold)).tracking(-0.4).monospacedDigit()
        .lineLimit(1).contentTransition(.numericText()).frame(minWidth: 52, alignment: .leading).fixedSize()
      VStack(spacing: 2) {
        stepArrow("chevron.up") { minute.wrappedValue = (minute.wrappedValue + 30) % 1440 }
        stepArrow("chevron.down") { minute.wrappedValue = (minute.wrappedValue + 1440 - 30) % 1440 }
      }
    }
  }

  func stepArrow(_ symbol: String, action: @escaping () -> Void) -> some View {
    Button { withAnimation(OB.quick) { action() } } label: {
      Image(systemName: symbol).font(Theme.Font.chevron).foregroundStyle(Theme.muted)
        .frame(width: 18, height: 12).background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.surface2))
    }.buttonStyle(OBPressStyle())
  }

  static func segments(_ h: WorkHours) -> [(Int, Int)] {
    h.isOvernight ? [(h.startMinute, 1440), (0, h.endMinute)].filter { $0.1 > $0.0 } : [(h.startMinute, h.endMinute)]
  }

  /// A 24-hour ribbon showing free hours and the best-focus window.
  var dayRibbon: some View {
    let p = store.settings.planner
    return GeometryReader { geo in
      let w = geo.size.width
      let x: (Int) -> CGFloat = { w * CGFloat($0) / 1440 }
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.surface2).frame(height: 22)
        ForEach(Self.segments(p.hours), id: \.0) { seg in
          RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(0.12))
            .frame(width: max(0, x(seg.1) - x(seg.0)), height: 22).offset(x: x(seg.0))
        }
        ForEach(Self.segments(p.deepWork), id: \.0) { seg in
          RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.primaryFill)
            .frame(width: max(0, x(seg.1) - x(seg.0)), height: 14).offset(x: x(seg.0), y: 4)
        }
        ForEach([0, 6, 12, 18, 24], id: \.self) { h in
          Text(TimeFormat.shortHour(h)).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(Theme.muted)
            .offset(x: min(w - (TimeFormat.uses24Hour ? 14 : 34), x(h * 60)), y: 28)
        }
      }
    }
    .frame(height: 42)
    .animation(OB.spring, value: p)
  }

  func permissionTile(symbol: String, title: String, state: AccessState, connect: @escaping () -> Void) -> some View {
    PermissionTile(symbol: symbol, title: title, state: state, action: "Connect", done: "Connected", connect: connect)
  }

  var calendarPicker: some View {
    let writable = flow.calendars.filter(\.isWritable)
    return VStack(alignment: .leading, spacing: 8) {
      if let note = j.calendarNote { OBBanner(text: note) }
      HStack {
        Text("Write blocks to").setupHint("New scheduled blocks are mirrored to this calendar. Other events still count as busy time.").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
        Spacer()
        if writable.isEmpty {
          Button("Try again") { flow.prepareCalendar() }.buttonStyle(OBChipStyle())
        } else {
          Picker("", selection: Binding(
            get: { store.settings.doBearCalendarId },
            set: { id in if let id { flow.chooseCalendar(id) } })) {
            if store.settings.doBearCalendarId == nil { Text("Choose…").tag(String?.none) }
            ForEach(writable) { c in Text(c.title).tag(String?.some(c.id)) }
          }.dsMenu()
        }
      }
      .padding(.horizontal, 14).frame(height: 42)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.canvas))
    }
  }

  // MARK: Your week · distractions

  var preset: BlockPreset? { store.settings.focus.presets.first }

  func updatePreset(_ change: (inout BlockPreset) -> Void) {
    store.updateSettings { s in
      if s.focus.presets.isEmpty { s.focus.presets = [BlockPreset(name: "Deep work")] }
      change(&s.focus.presets[0])
    }
  }

  var distractions: some View {
    BlockingSetup(
      preset: Binding(get: { preset ?? BlockPreset(name: "Deep work") }, set: { new in updatePreset { $0 = new } }),
      apps: flow.apps, pairing: env.engine.bridge.pairing,
      onSearching: { flow.searchingApps = $0 }, onEditingSite: { flow.editingSite = $0 })
    .frame(maxWidth: 640)
    .onAppear { flow.loadApps() }
  }
}

/// Row hover: a darker border and pointer, press 0.98.
/// One permission in setup: its button, a tick once allowed, or where to change it after a no.
struct PermissionTile: View {
  let symbol: String, title: String, state: AccessState, action: String, done: String
  let connect: () -> Void
  var body: some View {
    OBCard(padding: 12) {
      HStack(spacing: 12) {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
          .frame(width: 32, height: 32).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.surface2))
        Text(title).font(.system(size: 14, weight: .semibold))
        Spacer()
        switch state {
        case .granted:
          Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok).accessibilityLabel(done)
        case .denied:
          Text("Off in Settings").font(.system(size: 12)).foregroundStyle(Theme.muted)
        default:
          Button(action, action: connect).buttonStyle(OBChipStyle())
        }
      }
    }
  }
}

/// Setup's notification request, beside Calendar and Reminders.
private struct NotificationsTile: View {
  @ObservedObject private var access = NotificationAccess.shared
  var body: some View {
    PermissionTile(symbol: "bell", title: "Notifications", state: access.state, action: "Allow", done: "Allowed") { access.turnOn() }
      .setupHint("Tells you when a block is about to start. Change it any time in Settings.")
  }
}

struct HoverRowStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { StyleBody(configuration: configuration) }
  private struct StyleBody: View {
    let configuration: Configuration
    @State var hover = false
    var body: some View {
      configuration.label
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hover ? Theme.line2 : .clear))
        .scaleEffect(configuration.isPressed ? 0.98 : 1)
        .animation(OB.quick, value: hover).animation(OB.quick, value: configuration.isPressed)
        .onHover { hover = $0 }.pointerStyle(.link)
    }
  }
}
