import DoBearPlanner
import AppKit
import DoBearAI
import DoBearCore
import SwiftUI

// Chapters 5–7: goals (with the time check), promise, week one.

extension OnboardingPage {

  // MARK: Goals

  var goals: some View {
    VStack(alignment: .leading, spacing: 12) {
      timeCheck.reveal(2)
      ForEach(Array(j.goals.enumerated()), id: \.element.id) { i, goal in
        goalCard(goal, rank: i).reveal(3 + i)
      }
      HStack(spacing: 8) {
        Button { withAnimation(OB.spring) { flow.journey.goals.append(DraftGoal(colour: flow.freeColour(in: j.goals), weeklyHours: 3)); flow.rankPriorities() } } label: {
          HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 10, weight: .bold)); Text("Add a goal") }
        }.buttonStyle(OBChipStyle())
        Button { withAnimation(OB.spring) { flow.journey.goals.append(DraftGoal(priority: .worth, colour: 7, isSupportArea: true)) } } label: {
          HStack(spacing: 6) { Image(systemName: "circle.dashed").font(.system(size: 10, weight: .bold)); Text("Add a support area") }
        }.buttonStyle(OBChipStyle()).setupHint("Keep a responsibility visible without assigning it a weekly time target.")
        if flow.aiOn {
          Spacer()
          Button { flow.draftPlan(force: true) } label: { HStack(spacing: 6) { CoachMark(size: 13); Text("Redraft with Coach") } }
            .buttonStyle(OBChipStyle()).disabled(flow.busySkill != nil).opacity(flow.busySkill == nil ? 1 : 0.4)
        }
      }.padding(.top, 4).reveal(4 + j.goals.count)
    }
    .frame(maxWidth: 640)
  }

  /// Needed hours against free hours. Over the limit, the user picks how to make it fit (or keeps it).
  @ViewBuilder var timeCheck: some View {
    let need = j.neededHours
    if let free = j.freeHours, flow.overBy > 0 {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warn)
          Text("\(hours(need)) needed, \(hours(free)) free")
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        HoursBar(need: need, free: free)
        FlowLayout(spacing: 8, lineSpacing: 8) {
          if flow.fittedHours != nil {
            Button(fitLabel(flow.overBy)) { withAnimation(OB.spring) { flow.fitHours() } }.buttonStyle(OBChipStyle(selected: true))
          }
          Button("Adjust availability") { flow.back() }.buttonStyle(OBChipStyle())
          if let weeks = flow.spreadWeeks {
            Button("Spread over \(weeks) weeks") { withAnimation(OB.spring) { flow.spread(to: weeks) } }.buttonStyle(OBChipStyle())
          }
          if j.focusGoals.count > 1, let last = j.focusGoals.last {
            Button("Drop \(last.title)") { withAnimation(OB.spring) { flow.dropLowest() } }.buttonStyle(OBChipStyle())
          }
          Button("Keep anyway") { withAnimation(OB.spring) { flow.keepAnyway() } }.buttonStyle(OBQuietStyle())
        }
      }
      .padding(16)
      .background(RoundedRectangle(cornerRadius: OB.radius, style: .continuous).fill(Theme.warnSurface))
      .overlay(RoundedRectangle(cornerRadius: OB.radius, style: .continuous).strokeBorder(Theme.warn.opacity(0.2)))
    } else if let free = j.freeHours, need > 0 {
      FlowLayout(spacing: 12, lineSpacing: 8) {
        HoursBar(need: need, free: free).frame(width: 152)
        Text("\(hours(need)) of \(hours(free)) available").font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(Theme.ink2)
      }
    }
  }

  func fitLabel(_ overrun: Double) -> String {
    "\(hours(overrun)) over · Fit to my week"
  }

  func hours(_ h: Double) -> String { TimeFormat.duration(hours: h) }

  func goalBinding(_ id: UUID) -> Binding<DraftGoal> {
    Binding(
      get: { flow.journey.goals.first { $0.id == id } ?? DraftGoal() },
      set: { flow.updateDraftGoal($0) })
  }

  func optional(_ b: Binding<DraftGoal>, _ key: WritableKeyPath<DraftGoal, String?>) -> Binding<String> {
    Binding(get: { b.wrappedValue[keyPath: key] ?? "" }, set: { b.wrappedValue[keyPath: key] = $0.isEmpty ? nil : $0 })
  }

  func goalCard(_ goal: DraftGoal, rank: Int) -> some View {
    let b = goalBinding(goal.id)
    let colour = Theme.goal(goal.colour)
    let list = j.milestones(for: goal.id)
    let carriedOwn = goal.isCarried && list.isEmpty
    return OBCard(padding: 0) {
        VStack(alignment: .leading, spacing: 12) {
          HStack(spacing: 8) {
            OBInlineField(placeholder: goal.isSupportArea ? "Support area" : "Goal", text: b.title, size: 17, weight: .semibold)
            Spacer(minLength: 8)
            if !goal.isSupportArea { kindMenu(b) }
            colourDot(b)
            Button { withAnimation(OB.spring) { flow.removeGoal(goal.id) } } label: {
              Image(systemName: "xmark").font(Theme.Font.inlineClose).frame(width: 22, height: 22)
            }.buttonStyle(OBQuietStyle(color: Theme.faint)).accessibilityLabel("Remove")
          }
          if !goal.isSupportArea {
            HStack(spacing: 14) {
              hoursStepper(b).setupHint(goal.weekCount > 0 ? "Sessions a week. Change length and days in Your week."
                                                          : goal.hoursBasis ?? "Hours a week, all season.")
              if goal.goalKind == .outcome {
                HStack(spacing: 6) {
                  Text("Due").font(.system(size: 13)).foregroundStyle(Theme.ink2)
                  if let due = goal.resultDue {
                    DatePicker("", selection: Binding(get: { due }, set: { b.wrappedValue.resultDue = $0 }), displayedComponents: .date)
                      .labelsHidden().datePickerStyle(.compact).fixedSize()
                  } else {
                    Button("Set date") { b.wrappedValue.resultDue = j.lastDay }.buttonStyle(OBChipStyle())
                  }
                }
              }
            }.frame(minHeight: 32)
            if !flow.loadingGoals.contains(goal.id) { outlookRow(goal) }
            if !goal.isCarried {
              HStack(spacing: 8) {
                measureToggle(b)
                if goal.measureChoice == .count {
                  TextField("", value: b.target, format: .number, prompt: Text("Target").foregroundStyle(Theme.faint))
                    .textFieldStyle(.plain).font(.system(size: 13, weight: .medium)).monospacedDigit().frame(width: 52)
                  OBInlineField(placeholder: "unit", text: b.unit, size: 13, color: Theme.ink2).frame(width: 90)
                }
              }
            }
            if carriedOwn {
              Text(flow.isNewSeason ? "Milestones carried over from last season" : "Keeps its own milestones").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
            } else {
              milestoneList(goal, list)
            }
            MoreOptions {
              VStack(alignment: .leading, spacing: 12) {
                labelled("Done when", OBInlineField(placeholder: "For example, 12 prints framed", text: optional(b, \.doneDefinition), size: 13, color: Theme.ink2))
                labelled("Why", OBInlineField(placeholder: "Why it matters", text: b.why, size: 13, color: Theme.ink2))
                ifThenList(b)
              }
            }
          } else {
            OBInlineField(placeholder: "Why it matters", text: b.why, size: 13, color: Theme.ink2)
            if !list.isEmpty { milestoneList(goal, list) }
          }
        }
        .padding(.leading, 29).padding(.trailing, 14).padding(.top, 14).padding(.bottom, 18)
        // Drawn over the card, so its height always follows the fields.
        .overlay(alignment: .leading) {
          RoundedRectangle(cornerRadius: 2, style: .continuous).fill(goal.isSupportArea ? Theme.line2 : colour.solid)
            .frame(width: 3).padding(.vertical, 16).padding(.leading, 12)
        }
    }
  }

  /// One line when a goal is tight or can't add up, with the fixes as buttons. Nothing when it's comfortable.
  @ViewBuilder func outlookRow(_ goal: DraftGoal) -> some View {
    if let short = j.shortfall(goal) {
      let sessions = short.unit == .sessions
      let now = sessions ? "\(goal.weekCount) a week" : hours(Double(goal.weekMinutes) / 60) + " a week"
      outlookBox("Doesn’t add up", "\(now) reaches \(short.reached) of \(short.target)\(sessions ? "" : " hours").") {
        if let weekly = flow.weeklyFix(goal, short) {
          Button(sessions ? "Make it \(Int(weekly)) a week" : "Make it \(hours(weekly)) a week") {
            withAnimation(OB.spring) { flow.setWeekly(weekly, for: goal.id) }
          }.buttonStyle(OBChipStyle())
        }
        if short.reached > 0 {
          Button("Aim for \(short.reached)") { withAnimation(OB.spring) { flow.aimLower(goal.id) } }.buttonStyle(OBChipStyle())
        }
      }
    } else if let outlook = j.warning(goal) {
      let safer = flow.saferHours(goal, outlook)
      let fix = safer == nil ? outlook.saferPlan.map { " " + $0 } ?? "" : ""
      outlookBox(outlook.level == .unlikely ? "Unlikely" : "Tight", outlook.why + fix) {
        if let safer {
          Button("Make it \(hours(safer)) a week") { withAnimation(OB.spring) { flow.setWeekly(safer, for: goal.id) } }.buttonStyle(OBChipStyle())
        }
      }
    }
  }

  private func outlookBox(_ title: String, _ text: String, @ViewBuilder fixes: () -> some View) -> some View {
    FlowLayout(spacing: 8, lineSpacing: 8) {
      (Text(title).fontWeight(.semibold).foregroundStyle(Theme.warn) + Text("  " + TimeFormat.unbroken(text)).foregroundStyle(Theme.ink2))
        .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).frame(minHeight: 28)
      fixes()
    }
  }

  func labelled(_ label: String, _ field: some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 74, alignment: .leading)
      field
    }
  }

  private func kindHelp(_ kind: GoalKind) -> String {
    switch kind {
    case .standard: "Track hours, a count or milestones against a target."
    case .project: "Build or learn something in stages. Adjust the milestones as the scope changes."
    case .outcome: "Track preparation now and record the result when you receive it."
    case .stretch: "Track attempts at something challenging, even when the result is uncertain."
    case .keepUp: "Keep a measure within a chosen range over time."
    }
  }

  func kindMenu(_ b: Binding<DraftGoal>) -> some View {
    Button { choosingKind = b.wrappedValue.id } label: {
      HStack(spacing: 5) {
        Text(b.wrappedValue.goalKind.displayName).font(.system(size: 11, weight: .semibold))
        Image(systemName: "chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.faint)
      }
      .foregroundStyle(Theme.ink2).padding(.horizontal, 8).frame(height: 22).background(Capsule().fill(Theme.surface2))
    }
    .buttonStyle(.plain).fixedSize()
    .popover(isPresented: Binding(
      get: { choosingKind == b.wrappedValue.id },
      set: { if !$0 { choosingKind = nil } }
    )) {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(GoalKind.allCases) { kind in
          Button {
            b.wrappedValue.kind = kind
            choosingKind = nil
          } label: {
            HStack(alignment: .top, spacing: 10) {
              VStack(alignment: .leading, spacing: 3) {
                Text(kind.displayName).font(.system(size: 13, weight: .semibold))
                Text(kindHelp(kind)).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                  .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 0)
              if kind == b.wrappedValue.goalKind { Image(systemName: "checkmark") }
            }
            .padding(8).contentShape(Rectangle())
          }.buttonStyle(HoverRowStyle())
        }
      }.padding(8).frame(width: 320)
    }
    .accessibilityLabel("Type: \(b.wrappedValue.goalKind.displayName)")
  }

  private func weekLabel(_ amount: String) -> some View {
    HStack(spacing: 6) {
      Text(amount).font(.system(size: 14, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
      Text("a week").font(.system(size: 13)).foregroundStyle(Theme.ink2)
    }
  }

  func hoursStepper(_ b: Binding<DraftGoal>) -> some View {
    let goal = b.wrappedValue
    // The widest text the buttons can reach, so they stay under the pointer.
    let widest = goal.weekCount > 0
      ? "7 × \(TimeFormat.duration(minutes: goal.weekLength)) · \(TimeFormat.duration(minutes: 5 * goal.weekLength + 30))" : TimeFormat.duration(minutes: 630)
    return HStack(spacing: 6) {
      ZStack(alignment: .leading) {
        weekLabel(widest).hidden().accessibilityHidden(true)
        weekLabel(goal.weekText)
      }
      HStack(spacing: 2) {
        stepArrow("minus") { b.wrappedValue.stepWeek(-1) }
        stepArrow("plus") { b.wrappedValue.stepWeek(1) }
      }
    }
    .fixedSize()
  }

  /// Each plan is one block: "If" over "Then", in the same columns as the rows above.
  func ifThenList(_ b: Binding<DraftGoal>) -> some View {
    let list = b.wrappedValue.obstacles ?? []
    return VStack(alignment: .leading, spacing: 12) {
      ForEach(list) { o in
        Hairline()
        HStack(alignment: .top, spacing: 10) {
          VStack(alignment: .leading, spacing: 6) {
            labelled("If", OBInlineField(placeholder: "this gets in the way", text: obstacleBinding(b, o.id, \.obstacle), size: 13, color: Theme.ink2))
            labelled("Then", OBInlineField(placeholder: "I’ll…", text: obstacleBinding(b, o.id, \.plan), size: 13, color: Theme.ink))
          }
          Button { b.wrappedValue.obstacles = list.filter { $0.id != o.id } } label: {
            Image(systemName: "xmark").font(Theme.Font.inlineClose).foregroundStyle(Theme.faint).frame(width: 22, height: 18).contentShape(Rectangle())
          }.buttonStyle(OBPressStyle()).accessibilityLabel("Remove if–then plan")
        }
      }
      if list.count < 3 {
        Hairline()
        Button { b.wrappedValue.obstacles = list + [GoalObstacle()] } label: {
          HStack(spacing: 5) { Image(systemName: "plus").font(.system(size: 9, weight: .bold)); Text("If–then plan") }
        }.buttonStyle(OBQuietStyle(color: Theme.muted)).padding(.leading, -12).padding(.vertical, -6)
      }
    }
  }

  func obstacleBinding(_ b: Binding<DraftGoal>, _ id: UUID, _ key: WritableKeyPath<GoalObstacle, String>) -> Binding<String> {
    Binding(
      get: { b.wrappedValue.obstacles?.first { $0.id == id }?[keyPath: key] ?? "" },
      set: { v in if let i = b.wrappedValue.obstacles?.firstIndex(where: { $0.id == id }) { b.wrappedValue.obstacles?[i][keyPath: key] = v } })
  }

  func milestoneList(_ goal: DraftGoal, _ list: [DraftMilestone]) -> some View {
    let colour = Theme.goal(goal.colour)
    let loading = flow.loadingGoals.contains(goal.id)
    return VStack(alignment: .leading, spacing: 0) {
      HStack {
        OBLabel(text: goal.goalKind == .outcome && list.contains { $0.starter == true } ? "Preparation and topics" : goal.goalKind.milestoneLabel).setupHint("Checkpoints that show progress towards this goal.")
        Spacer()
        if loading {
          Button { flow.cancelCoach() } label: { Text("Cancel") }.buttonStyle(OBQuietStyle(color: Theme.ink2))
        } else if flow.aiOn {
          Button { flow.redraftMilestones(for: goal.id) } label: { Text("Redraft") }
            .buttonStyle(OBQuietStyle(color: Theme.ink2)).disabled(flow.busySkill != nil)
        }
      }
      if !loading, !list.isEmpty, list.allSatisfy({ $0.starter == true }) {
        Text("A starting point for this type of goal. Change anything.").font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.top, 2).padding(.bottom, 2)
      }
      if loading {
        CoachThinkingView(phrases: (flow.busySkill ?? .draftMilestones).thinkingPhrases).padding(.vertical, 12)
      } else {
      if let failed = flow.goalNotice, failed.id == goal.id {
        Text(failed.text).font(.system(size: 13)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
      }
      ForEach(Array(list.enumerated()), id: \.element.id) { i, m in
        milestoneRow(m, index: i, colour: colour, last: i == list.count - 1)
      }
      Button {
        withAnimation(OB.spring) {
          let week = min(j.weeks, (list.compactMap(\.dueWeek).max() ?? 0) + 2)
          flow.journey.milestones.append(DraftMilestone(goalID: goal.id, tasks: [DraftTask()], weight: nil, dueWeek: max(1, week)))
        }
      } label: {
        HStack(spacing: 5) { Image(systemName: "plus").font(.system(size: 9, weight: .bold)); Text("Add \(goal.goalKind.milestoneLabel.lowercased().dropLast())") }
      }.buttonStyle(OBQuietStyle(color: Theme.muted)).padding(.leading, -12)
      }
    }
  }

  func milestoneBinding(_ id: UUID) -> Binding<DraftMilestone> {
    Binding(
      get: { flow.journey.milestones.first { $0.id == id } ?? DraftMilestone(goalID: UUID()) },
      set: { new in if let i = flow.journey.milestones.firstIndex(where: { $0.id == id }) { flow.journey.milestones[i] = new } })
  }

  func milestoneRow(_ m: DraftMilestone, index: Int, colour: (solid: Color, surface: Color, text: Color), last: Bool) -> some View {
    let b = milestoneBinding(m.id)
    let open = openMilestones.contains(m.id)
    let total = m.tasks.reduce(0) { $0 + $1.minutes }
    let count = j.milestones(for: m.goalID).count
    return HStack(alignment: .milestoneTitle, spacing: 12) {
      VStack(spacing: 0) {
        Text("\(index + 1)").font(.system(size: 10.5, weight: .bold)).monospacedDigit().foregroundStyle(colour.text)
          .frame(width: 22, height: 22).background(Circle().fill(colour.surface))
          .alignmentGuide(.milestoneTitle) { $0[VerticalAlignment.center] }
        if !last { Rectangle().fill(Theme.line).frame(width: 1).frame(maxHeight: .infinity) }
      }
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          OBInlineField(placeholder: "Milestone", text: b.title, size: 14, weight: .semibold)
          Spacer(minLength: 6)
          Menu {
            ForEach([5, 10, 15, 20, 25, 30, 40, 50, 60, 100], id: \.self) { w in Button("\(w)%") { b.wrappedValue.weight = Double(w) } }
            Button("Even share") { b.wrappedValue.weight = nil }
          } label: {
            Text(m.weight.map { "\(Int($0))%" } ?? "Even").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.ink2)
              .padding(.horizontal, 7).frame(height: 20).background(Capsule().fill(Theme.surface2))
          }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().setupHint("Share of the goal’s progress.")
          Menu {
            ForEach(1...j.weeks, id: \.self) { w in Button("Week \(w)") { b.wrappedValue.dueWeek = w } }
          } label: {
            Text(TimeFormat.date(flow.due(m, order: index, of: count)))
              .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Theme.muted)
          }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().setupHint("The week this milestone should be complete. Select to change it.")
          Button { withAnimation(OB.spring) { if open { openMilestones.remove(m.id) } else { openMilestones.insert(m.id) } } } label: {
            HStack(spacing: 4) {
              Text("\(m.tasks.count) \(m.tasks.count == 1 ? "task" : "tasks") · \(TimeFormat.duration(minutes: total))").monospacedDigit()
              Image(systemName: "chevron.right").font(Theme.Font.chevron).rotationEffect(.degrees(open ? 90 : 0))
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted).fixedSize()
          }.buttonStyle(OBPressStyle()).setupHint("Show or hide the tasks and time estimates for this milestone.")
          Button { withAnimation(OB.spring) { flow.journey.milestones.removeAll { $0.id == m.id } } } label: {
            Image(systemName: "xmark").font(Theme.Font.inlineClose).frame(width: 18, height: 18)
          }.buttonStyle(OBQuietStyle(color: Theme.faint)).accessibilityLabel("Remove milestone")
        }.alignmentGuide(.milestoneTitle) { $0[VerticalAlignment.center] }
        if m.tasksOutdated && !m.tasks.isEmpty {
          Button("Update tasks") { withAnimation(OB.spring) { flow.updateTasks(of: m.id); _ = openMilestones.insert(m.id) } }
            .buttonStyle(OBChipStyle()).setupHint("Replaces this milestone’s tasks to match its new name.")
        }
        if open {
          ForEach(m.tasks) { task in
            HStack(spacing: 8) {
              RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.line2, lineWidth: 1.2).frame(width: 13, height: 13)
              OBInlineField(placeholder: "Key task", text: taskBinding(b, task.id), size: 13, color: Theme.ink2).setupHint(task.note ?? "A specific action that moves this milestone forward.")
              Menu {
                ForEach(Array(Set([5, 10, 15, 30, 45, 60, 90, 120, 180, task.minutes])).sorted(), id: \.self) { mins in
                  Button(TimeFormat.duration(minutes: mins)) { if let i = b.wrappedValue.tasks.firstIndex(where: { $0.id == task.id }) { b.wrappedValue.tasks[i].minutes = mins } }
                }
              } label: {
                Text(TimeFormat.duration(minutes: task.minutes)).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Theme.muted)
              }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().setupHint("Estimated time to complete this task.")
              Button { withAnimation(OB.spring) { b.wrappedValue.tasks.removeAll { $0.id == task.id } } } label: {
                Image(systemName: "xmark").font(Theme.Font.inlineClose).frame(width: 18, height: 18)
              }.buttonStyle(OBQuietStyle(color: Theme.faint)).accessibilityLabel("Remove task")
            }
            .padding(.horizontal, 10).frame(minHeight: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.canvas))
          }
          Button { withAnimation(OB.spring) { b.wrappedValue.tasks.append(DraftTask()) } } label: {
            HStack(spacing: 5) { Image(systemName: "plus").font(.system(size: 9, weight: .bold)); Text("Key task") }
          }.buttonStyle(OBQuietStyle(color: Theme.muted)).padding(.leading, -12)
        }
      }
      .padding(.bottom, 10)
    }
    .padding(.top, 6)
  }

  func taskBinding(_ m: Binding<DraftMilestone>, _ id: UUID) -> Binding<String> {
    Binding(
      get: { m.wrappedValue.tasks.first { $0.id == id }?.title ?? "" },
      set: { v in
        guard let i = m.wrappedValue.tasks.firstIndex(where: { $0.id == id }) else { return }
        m.wrappedValue.tasks[i].title = v
        if let minutes = TaskText.minutes(in: v) { m.wrappedValue.tasks[i].minutes = minutes }
      })
  }

  /// Measure: Hours · Milestones · Sessions (habit-style goals) or Count, preselected by goal type (Q15).
  func measureToggle(_ b: Binding<DraftGoal>) -> some View {
    let goal = b.wrappedValue
    let values: [MeasureChoice] = [.hours, .milestones, goal.weekCount > 0 ? .sessions : .count]
    return HStack(spacing: 8) {
      Text("Measure").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
      OBSegmented(values: values.contains(goal.measureChoice) ? values : values + [goal.measureChoice], selection: Binding(
        get: { b.wrappedValue.measureChoice },
        set: { b.wrappedValue.chosenMeasure = $0; b.wrappedValue.measure = $0.measure })) { $0.label }
    }
    .setupHint("What moves this goal’s progress bar.")
  }

  /// Click to cycle the goal colour.
  func colourDot(_ b: Binding<DraftGoal>) -> some View {
    Button { withAnimation(OB.quick) { b.wrappedValue.colour = (b.wrappedValue.colour + 1) % 8 } } label: {
      Circle().fill(Theme.goal(b.wrappedValue.colour).solid).frame(width: 12, height: 12)
        .overlay(Circle().strokeBorder(Theme.surface, lineWidth: 2)).frame(width: 22, height: 22).contentShape(Circle())
    }
    .buttonStyle(OBPressStyle())
    .accessibilityLabel("Colour: \(Theme.goalColorNames[b.wrappedValue.colour % 8])")
  }

  // MARK: Promise

  /// The season letter: the opening line, the full letter in paragraphs, then the signature. Sized to fit without scrolling.
  var promise: some View {
    OBCard(padding: 18) {
      VStack(alignment: .leading, spacing: 10) {
        ViewThatFits(in: .vertical) {
          letterText(16)
          letterText(15)
          letterText(14)
          letterText(13)
          letterText(12)
          letterText(11)
          letterText(10)
        }
        Rectangle().fill(Theme.line).frame(height: 1)
        signatureArea.fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: 640)
    .reveal(2)

  }

  private func letterText(_ size: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: size * 0.7) {
      TextField("Opening line", text: $flow.journey.identity, axis: .vertical)
        .textFieldStyle(.plain).font(.system(size: size + 5, weight: .semibold)).tracking(-0.3)
        .foregroundStyle(Theme.ink).focusEffectDisabled()
      TextField("My letter", text: Binding(get: { flow.journey.letterBody ?? "" },
                                          set: { flow.journey.letterBody = $0 }), axis: .vertical)
        .textFieldStyle(.plain).font(.system(size: size)).lineSpacing(size >= 14 ? 2 : 0)
        .foregroundStyle(Theme.ink2).focusEffectDisabled()
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  /// Draw or type your name, on one row.
  var signatureArea: some View {
    HStack(alignment: .bottom, spacing: 16) {
      Group {
        if j.drawSignature {
          SignaturePad(strokes: $flow.journey.strokes).frame(height: 64)
        } else {
          VStack(alignment: .leading, spacing: 2) {
            TextField("", text: Binding(get: { j.signature }, set: {
              flow.journey.typedByUser = true
              flow.journey.signature = $0
            }), prompt: Text("Your name").font(.system(size: 14)).foregroundStyle(Theme.faint))
              .textFieldStyle(.plain).font(onboardingSignatureFont(size: 32)).foregroundStyle(Theme.ink)
              .focusEffectDisabled().frame(height: 50)
            Rectangle().fill(Theme.line2).frame(height: 1)
          }
        }
      }
      .frame(maxWidth: 340)
      Spacer(minLength: 8)
      VStack(alignment: .trailing, spacing: 8) {
        OBSegmented(values: [true, false], selection: $flow.journey.drawSignature) { $0 ? "Draw" : "Type" }
        HStack(spacing: 10) {
          if j.drawSignature && !j.strokes.isEmpty {
            Button("Clear") { flow.journey.strokes = [] }.buttonStyle(OBQuietStyle(color: Theme.muted)).padding(.vertical, -6)
          }
          Text(TimeFormat.longDate((j.signedAt ?? .now), year: true))
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
        }
      }
    }
  }

  // MARK: Week one

  /// Half pace · Full plan, the one that suits the free time preselected. Redrafts the week when changed.
  var firstWeekFill: some View {
    let booked = (j.plan?.ops ?? []).compactMap(\.after).reduce(0) { $0 + $1.minutes }
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Text("First week").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
        OBSegmented(values: FirstWeekPlanner.Fill.allCases, selection: Binding(
          get: { flow.weekFill },
          set: { flow.journey.firstWeekFill = $0; flow.planFirstWeek() })) {
          $0 == (flow.weekSums?.recommended ?? .easeIn) ? $0.label + " (recommended)" : $0.label
        }
      }
      if let sums = flow.weekSums {
        Text(TimeFormat.unbroken(FirstWeekPlanner.paceNote(booked: booked, asked: sums.asked, free: sums.free)))
          .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
      }
    }
  }

  var launch: some View {
    let ops = j.plan?.ops ?? []
    let blocks = ops.compactMap(\.after)
    return VStack(alignment: .leading, spacing: 18) {
      if !j.planKept { firstWeekFill.reveal(2) }
      if let summary = j.plan?.summary, !summary.isEmpty {
        OBBanner(text: summary, tone: Theme.muted, surface: Theme.canvas, symbol: "checklist")
      }
      VStack(alignment: .leading, spacing: 7) {
        ForEach(j.focusGoals) { g in
          let booked = store.blocks.filter { !$0.kind.isReservation && $0.goalId == g.id && !$0.isDeleted && $0.start >= flow.firstWeek.start && $0.start < flow.firstWeek.end }
          let sessions = (blocks + booked).filter { $0.goalId == g.id }
          let planned = Double((g.weekCount > 0 ? sessions : blocks).filter { $0.goalId == g.id }.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }) / 60
          HStack(spacing: 10) {
            Circle().fill(Theme.goal(g.colour).solid).frame(width: 7, height: 7)
            Text(g.title).font(.system(size: 13, weight: .medium)).lineLimit(1).frame(width: 220, alignment: .leading)
            GeometryReader { geo in
              let target = max(0.01, Double(g.weekMinutes) / 60)
              ZStack(alignment: .leading) {
                Capsule().fill(Theme.surface2)
                Capsule().fill(Theme.goal(g.colour).solid).frame(width: geo.size.width * min(1, planned / target))
              }
            }.frame(height: 6)
            Text(g.weekCount > 0 ? "\(sessions.count) of \(g.weekCount) sessions" : "\(hours(planned)) of \(hours(g.weeklyHours ?? 0))").font(.system(size: 12)).monospacedDigit()
              .foregroundStyle(Theme.muted).frame(width: 146, alignment: .trailing)
          }
        }
      }.frame(maxWidth: 640).reveal(3)
      MiniWeekGrid(start: flow.firstWeek.start, blocks: blocks, colour: { id in
        Theme.goal(j.goals.first { $0.id == id }?.colour ?? 7)
      }, kept: j.planKept, hours: store.settings.planner.hours)
      .frame(height: 330).reveal(4)
      if blocks.isEmpty && (j.plan?.summary.isEmpty ?? true) {
        OBBanner(text: "No free time fits this week. You can plan it from the calendar.", tone: Theme.muted, surface: Theme.canvas, symbol: "calendar")
      }
    }
    .frame(maxWidth: 640)
  }

}

/// Needed against free hours: ink up to the free mark, warning colour beyond it.
struct HoursBar: View {
  let need: Double
  let free: Double
  var body: some View {
    GeometryReader { geo in
      let scale = max(need, free, 1)
      let w = geo.size.width
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.surface2)
        Capsule().fill(need > free ? Theme.warn : Theme.ink).frame(width: w * min(1, need / scale))
        Rectangle().fill(Theme.ink.opacity(0.5)).frame(width: 2, height: 12).offset(x: w * min(1, free / scale) - 1)
      }
    }
    .frame(height: 8)
    .animation(OB.spring, value: need)
  }
}

/// Draw a signature with the trackpad or mouse. Points are kept on a 0–1 square so it scales anywhere.
struct SignaturePad: View {
  @Binding var strokes: [SignatureStroke]
  @State private var current = SignatureStroke()
  var body: some View {
    GeometryReader { geo in
      let size = geo.size
      ZStack(alignment: .bottomLeading) {
        Rectangle().fill(Theme.line2).frame(height: 1).padding(.bottom, 12)
        if strokes.isEmpty && current.points.isEmpty {
          Text("Sign here").font(onboardingSignatureFont(size: 22)).foregroundStyle(Theme.faint).padding(.bottom, 18)
        }
        SignatureShape(strokes: strokes + [current])
          .stroke(Theme.ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
      }
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0)
        .onChanged { v in
          current.points += [Double(max(0, min(1, v.location.x / size.width))), Double(max(0, min(1, v.location.y / size.height)))]
        }
        .onEnded { _ in
          if !current.points.isEmpty { strokes.append(current) }
          current = SignatureStroke()
        })
      .pointerStyle(.default)
    }
    .accessibilityLabel("Signature")
  }
}

/// Seven columns of the first week with the proposed blocks laid on them.
/// The scale runs over the work hours (overnight hours continue past midnight in the same column),
/// block heights are proportional, and blocks that would touch on screen sit side by side.
struct MiniWeekGrid: View {
  let start: Date
  let blocks: [Block]
  let colour: (UUID?) -> (solid: Color, surface: Color, text: Color)
  let kept: Bool
  let hours: WorkHours

  struct Placed: Identifiable {
    let block: Block
    let day: Int
    let from: Int
    let to: Int
    var lane = 0
    var lanes = 1
    var id: UUID { block.id }
  }

  /// Day column and minutes on the work-day scale. Times after midnight inside an overnight window belong to the previous day.
  static func place(_ blocks: [Block], start: Date, hours: WorkHours, cal: Calendar = AppCalendar.current) -> [Placed] {
    blocks.compactMap { b in
      var day = cal.dateComponents([.day], from: cal.startOfDay(for: start), to: cal.startOfDay(for: b.start)).day ?? 0
      var sm = cal.component(.hour, from: b.start) * 60 + cal.component(.minute, from: b.start)
      if hours.spillMinutes > 0 && sm < hours.spillMinutes && sm < hours.startMinute { sm += 1440; day -= 1 }
      let em = sm + max(1, Int(b.end.timeIntervalSince(b.start) / 60))
      return (0..<7).contains(day) ? Placed(block: b, day: day, from: sm, to: em) : nil
    }
  }

  var body: some View {
    let placed = Self.place(blocks, start: start, hours: hours)
    let first = (min(hours.startMinute, placed.map(\.from).min() ?? hours.startMinute) / 60) * 60
    let rawLast = max(hours.effectiveEndMinute, placed.map(\.to).max() ?? 0)
    let last = max(first + 240, ((rawLast + 59) / 60) * 60)
    let cal = AppCalendar.current
    GeometryReader { geo in
      let gutter: CGFloat = 34
      let colW = (geo.size.width - gutter) / 7
      let top: CGFloat = 34
      let h = geo.size.height - top
      let y: (Int) -> CGFloat = { top + h * CGFloat($0 - first) / CGFloat(last - first) }
      let laid = Self.lanes(placed, y: y)
      let step = (last - first) > 12 * 60 ? 180 : 120
      ZStack(alignment: .topLeading) {
        ForEach(Array(stride(from: first, through: last, by: step)), id: \.self) { m in
          Rectangle().fill(Theme.line.opacity(0.7)).frame(width: geo.size.width - gutter, height: 1).offset(x: gutter, y: y(m))
          Text(TimeFormat.shortHour(m / 60)).font(.system(size: 10, weight: .medium)).monospacedDigit()
            .foregroundStyle(Theme.faint).offset(x: TimeFormat.uses24Hour ? 4 : 0, y: y(m) - 6)
        }
        ForEach(0..<7, id: \.self) { d in
          let day = cal.date(byAdding: .day, value: d, to: start)!
          VStack(spacing: 1) {
            Text(TimeFormat.weekday(day).uppercased()).font(.system(size: 9, weight: .semibold)).tracking(0.6)
              .foregroundStyle(Theme.muted)
            Text(day.formatted(.appDate.day())).font(.system(size: 12, weight: .semibold)).monospacedDigit()
              .foregroundStyle(cal.isDate(day, inSameDayAs: AppCalendar.today(now: AppClock.now)) ? Theme.today : Theme.ink)
          }
          .frame(width: colW).offset(x: gutter + CGFloat(d) * colW)
          if d > 0 {
            Rectangle().fill(Theme.line.opacity(0.6)).frame(width: 1, height: h).offset(x: gutter + CGFloat(d) * colW, y: top)
          }
        }
        ForEach(laid) { p in
          let c = colour(p.block.goalId)
          let y0 = y(p.from), y1 = max(y0 + 14, y(p.to))
          let height = y1 - y0 - 1
          let laneW = (colW - 4) / CGFloat(p.lanes)
          // Too narrow or too short to read: colour only. The hint has the full title.
          let readable = laneW >= 60 && y(p.to) - y(p.from) >= 11
          let time = TimeFormat.minuteLabel(p.from)
          let length = TimeFormat.duration(minutes: p.to - p.from)
          VStack(alignment: .leading, spacing: 0) {
            if readable && height >= 13 {
              Text(p.block.title).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(c.text)
                .lineLimit(max(1, Int((height - 14) / 12))).truncationMode(.tail)
            }
            if readable && height >= 26 {
              Text("\(time) · \(length)").font(.system(size: 8.5)).monospacedDigit().foregroundStyle(c.text.opacity(0.7)).lineLimit(1)
            }
          }
          .padding(.leading, 6).padding(.trailing, 3).padding(.vertical, height >= 13 ? 1.5 : 0)
          .frame(width: max(4, laneW - 2), height: max(4, height), alignment: .topLeading)
          .clipped()
          .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(c.surface))
          .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1).fill(c.solid).frame(width: 2.5).padding(.vertical, 1) }
          .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(kept ? .clear : c.solid.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: kept ? [] : [3, 2])))
          .setupHint("\(p.block.title), \(time), \(length)")
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("\(p.block.title), \(time), \(length)")
          .offset(x: gutter + CGFloat(p.day) * colW + 2 + CGFloat(p.lane) * laneW, y: y0)
        }
      }
    }
    .padding(14)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
  }

  /// Blocks whose drawn rectangles (with a minimum height) would touch share the column in lanes.
  static func lanes(_ placed: [Placed], y: (Int) -> CGFloat) -> [Placed] {
    var out: [Placed] = []
    for d in 0..<7 {
      let day = placed.filter { $0.day == d }.sorted { $0.from < $1.from }
      var group: [Placed] = [], groupEnd: CGFloat = -.infinity
      func flush() {
        let n = group.count
        for i in group.indices { group[i].lane = i; group[i].lanes = n }
        out += group; group = []
      }
      for p in day {
        let top = y(p.from), bottom = max(top + 14, y(p.to))
        if top < groupEnd { group.append(p) } else { flush(); group = [p] }
        groupEnd = max(groupEnd, bottom)
      }
      flush()
    }
    return out
  }
}


private extension VerticalAlignment {
  enum MilestoneTitle: AlignmentID {
    static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
  }
  static let milestoneTitle = VerticalAlignment(MilestoneTitle.self)
}
