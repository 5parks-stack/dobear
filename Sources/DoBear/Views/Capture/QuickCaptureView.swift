import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

struct QuickCaptureView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @StateObject private var request = CoachUIRequest()
  @State private var dictation = LocalDictation()
  @State private var holding = false
  @State private var words = ""
  @State private var notes = ""
  @State private var minutes: Int = 30
  @State private var goal: UUID?
  @State private var date: Date?
  @State private var drafts: [TaskItem] = []
  @State private var editingDate = false
  @State private var editingMinutes = false
  @State private var editingNotes = false
  @State private var message: String?
  private func parse(_ s: String) -> ParsedCapture {
    QuickCaptureParser.parse(s, goals: store.goals, now: AppClock.now, calendar: env.calendar)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Image(systemName: "plus.circle").foregroundStyle(.secondary)
        ZStack(alignment: .topLeading) {
          if words.isEmpty {
            Text("Capture a task…").font(.title3).foregroundStyle(.secondary).padding(.leading, 5)
          }
          CaptureEditor(words: $words, tokens: parse(words).tokens, submit: { save(schedule: $0) })
        }.frame(height: words.contains(where: \.isNewline) ? 70 : 28)
        Button {
          close()
        } label: {
          Image(systemName: "xmark.circle.fill")
        }.buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Close").accessibilityLabel("Close")
      }
      // One task's details; several drafts each keep what was typed on their own line.
      if drafts.isEmpty { HStack {
        // "tomorrow" on its own is a day, not midnight.
        Button(date.map { $0 == env.calendar.startOfDay(for: $0) ? TimeFormat.day($0) : TimeFormat.dayTime($0) } ?? "Date") {
          editingDate.toggle()
        }
        .popover(isPresented: $editingDate) {
          VStack {
            // Starts at midnight, so picking only a day stays a day.
            DatePicker("Date", selection: Binding(get: { date ?? env.todayWorkDay }, set: { date = $0 }))
            Button("Clear") {
              date = nil
              editingDate = false
            }
          }.padding()
        }
        Button("\(minutes) min") { editingMinutes.toggle() }
          .popover(isPresented: $editingMinutes) {
            Stepper("\(minutes) min", value: $minutes, in: 1...1440).padding()
          }
        let goalTitle = store.goals.first { $0.id == goal }?.title.menuTitle(24) ?? "No goal"
        CardMenu(choices: [.pick("No goal", on: goal == nil) { goal = nil }]
          + store.goals.map { g in .pick(g.title.menuTitle(24), on: goal == g.id) { goal = g.id } }) {
          Text(goalTitle) + Text("  ") + Text(Image(systemName: "chevron.down")).font(Theme.Font.chevron)
        }
        .fixedSize().accessibilityLabel("Goal").accessibilityValue(goalTitle)
        Button("Notes") { editingNotes.toggle() }.popover(isPresented: $editingNotes) {
          TextField("Notes", text: $notes, axis: .vertical).frame(width: 240).padding()
        }
      } }
      if !drafts.isEmpty {
        ScrollView {
          VStack {
            ForEach($drafts) { $draft in
              HStack {
                TextField("Task", text: $draft.title)
                Button {
                  drafts.removeAll { $0.id == draft.id }
                } label: {
                  Image(systemName: "minus.circle")
                }.help("Remove").accessibilityLabel("Remove")
              }
            }
          }
        }.frame(maxHeight: 180)
        let named = drafts.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
        Button("Add \(named.count) \(named.count == 1 ? "task" : "tasks")") {
          store.mutate { $0.tasks.append(contentsOf: named) }
          close()
        }.disabled(named.isEmpty)
      } else {
        HStack {
          Label(holding ? "Listening…" : "Hold to speak", systemImage: "mic")
            .padding(5).background(.quaternary, in: Capsule())
            .gesture(
              DragGesture(minimumDistance: 0).onChanged { _ in
                guard !holding else { return }
                holding = true
                dictation.start { text in
                  words = text
                  brainDump()
                }
              }.onEnded { _ in
                holding = false
                if dictation.isListening {
                  dictation.stop()
                } else if dictation.busy {
                  dictation.cancel()
                }
              })
          Button(env.coach.isEnabled ? "Brain dump with Coach" : "Brain dump") { brainDump() }.disabled(words.isEmpty || request.busy)
          Spacer()
          Button("Schedule ⌥↩") { save(schedule: true) }.disabled(request.busy || parse(words).title.isEmpty)
          Button("Add ↩") { save(schedule: false) }.disabled(request.busy || parse(words).title.isEmpty)
        }
      }
      if let error = message ?? dictation.error { Text(error).foregroundStyle(.secondary) }
    }.padding(18).frame(width: 560)
      .modifier(CoachRequestPresentation(request: request))
      .onDisappear { dictation.cancel() }
      .onChange(of: words) { old, new in
        let previous = parse(old)
        let parsed = parse(new)
        if previous.date != parsed.date { date = parsed.date }
        if previous.goalID != parsed.goalID { goal = parsed.goalID }
        if previous.durationMinutes != parsed.durationMinutes {
          minutes = parsed.durationMinutes ?? 30
        }
        message = nil
      }
  }
  private func close() {
    env.panels.close("capture")
    if env.sheet == .capture { env.sheet = nil }
  }
  static func draft(_ parsed: ParsedCapture) -> TaskItem {
    TaskItem(
      title: parsed.title, goalId: parsed.goalID, estimateMinutes: parsed.durationMinutes ?? 30,
      dueDate: parsed.dueDate ?? parsed.date, tags: parsed.priority.map { [$0] } ?? [])
  }
  private func brainDump() {
    if env.coach.isEnabled {
      request.prepare(.brainDump, env: env, words: words) { drafts = $0.drafts }
    } else {
      drafts = words.split(whereSeparator: \.isNewline).map { Self.draft(parse(String($0))) }.filter {
        !$0.title.isEmpty
      }
    }
  }
  private func save(schedule: Bool) {
    guard drafts.isEmpty, !request.busy else { return }
    let parsed = parse(words)
    var task = Self.draft(parsed)
    guard !task.title.isEmpty else { return }
    task.goalId = goal
    task.notes = notes
    task.estimateMinutes = minutes
    task.dueDate = parsed.dueDate ?? (schedule ? nil : date)
    var ops: [ChangeOp] = []
    if schedule {
      let start = date.map { env.calendar.startOfDay(for: $0) } ?? AppClock.now
      let range = DateInterval(
        start: start, end: env.calendar.date(byAdding: .day, value: 7, to: start)!)
      let snapshot = env.liveInput(range)
      var windows: [DateInterval] = [], reason = ""
      if let date {
        switch FindTime.picked(date, for: task, input: snapshot) {
        case .book(let window, let why): windows = [window]; reason = why
        case .taken(let title): message = "“\(title)” is at that time. Pick another."
        case .gone: message = "That time has gone. Pick another."
        case .full: message = "No free time that day. Pick another date."
        }
      } else if let candidate = FindTime.candidates(for: task, input: snapshot, limit: 1).first {
        windows = candidate.chunks; reason = candidate.reason
      } else {
        message = "No free time this week. Pick another date."
      }
      guard !windows.isEmpty else { return }
      ops = windows.map { window in
        let block = Block(
          title: task.title, taskId: task.id, goalId: task.goalId, start: window.start,
          end: window.end)
        return ChangeOp(kind: .add, before: nil, after: block, reason: reason)
      }
    }
    store.upsert(task, in: \.tasks)
    if !ops.isEmpty {
      env.applyChangeSet(.init(source: .user, title: "Schedule " + task.title, ops: ops))
    }
    close()
  }
}
