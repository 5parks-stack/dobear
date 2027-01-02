import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI
import UniformTypeIdentifiers

/// Write or edit an entry: template fields, mood and energy check-in, Markdown body, links and photos.
struct JournalEditor: View {
  @State var entry: Reflection
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  @State private var focusMode = false
  @State private var tagText = ""
  init(entry: Reflection) { _entry = State(initialValue: entry) }

  private var template: JournalTemplate { entry.templateKind ?? (entry.kind == .weekly ? .weekly : .free) }
  private var isNew: Bool { !store.reflections.contains { $0.id == entry.id } }

  var body: some View {
    VStack(spacing: 0) {
      header
      Hairline()
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if !focusMode {
            checkIn
            ForEach(JournalTemplateInfo.fields(template, custom: store.settings.journalCustomPrompts ?? [])) { f in
              VStack(alignment: .leading, spacing: 5) {
                Text(f.prompt).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink2)
                TextField("", text: answer(f.id), axis: .vertical)
                  .textFieldStyle(.plain).font(Theme.Font.bodyLarge).lineLimit(1...4)
                  .padding(.horizontal, 10).padding(.vertical, 8)
                  .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
              }
            }
          }
          if let prompt = entry.answers?["prompt"], !prompt.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text(prompt).font(.system(size: focusMode ? 20 : 15, weight: .semibold)).foregroundStyle(Theme.ink)
              Spacer(minLength: 0)
              IconButton("xmark", label: "Remove prompt", size: 20) { entry.answers?["prompt"] = nil }
            }
          } else if template == .free {
            Button { entry.answers = (entry.answers ?? [:]).merging(["prompt": JournalPrompts.prompt(for: AppClock.now, offset: 0, calendar: AppCalendar.current)]) { $1 } } label: {
              Text("Use a prompt").font(Theme.Font.caption)
            }.buttonStyle(.ds(.ghost, size: .small))
          }
          MarkdownEditor(text: $entry.text, placeholder: template == .free ? "Write freely…" : "Anything else…",
                         minHeight: focusMode ? 420 : 180, focusMode: focusMode)
            .padding(12)
            .background(Theme.surface2.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          if !focusMode {
            attachments
            links
          }
        }
        .padding(focusMode ? 48 : 22)
        .frame(maxWidth: focusMode ? 680 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .frame(maxWidth: .infinity)
      Hairline()
      footer
    }
    // r7d bug 9: never a fixed size. Resizable, at least 640×560, so it is never clipped.
    .frame(minWidth: 640, idealWidth: focusMode ? 860 : 720, maxWidth: .infinity,
           minHeight: 560, idealHeight: focusMode ? 720 : 640, maxHeight: .infinity)
    .background(Theme.surface)
    .clipped()
    .animation(DS.animation(Theme.Motion.surface), value: focusMode)
    .onExitCommand { close() }.draftForm()
    .keepsTyping(entry.id, value: entry, save: save)
  }

  private var header: some View {
    HStack(spacing: 10) {
      Menu {
        ForEach(JournalTemplate.allCases) { t in
          Button { entry.template = t.rawValue; entry.kind = JournalTemplateInfo.kind(t) } label: {
            Text(JournalTemplateInfo.title(t))
          }
        }
      } label: {
        HStack(spacing: 6) {
          Text(JournalTemplateInfo.title(template)).font(Theme.Font.title)
          Image(systemName: "chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
        }
        .foregroundStyle(Theme.ink)
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      JournalDateButton(date: $entry.date)
      Spacer()
      Button { focusMode.toggle() } label: {
        Label(focusMode ? "Show details" : "Just write", systemImage: focusMode ? "list.bullet" : "text.alignleft")
      }
      .buttonStyle(.ds(.ghost, size: .small))
      IconButton("xmark", label: "Close", size: 24) { close() }
    }
    .padding(.horizontal, 22).padding(.vertical, 14)
  }

  private var checkIn: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 18) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Mood").font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
          HStack(spacing: 4) {
            ForEach(1...5, id: \.self) { m in
              let on = entry.mood == m
              Button { entry.mood = on ? nil : m } label: {
                MoodGlyph(level: m, size: 14, tint: on ? .white : nil)
                  .frame(width: 34, height: 30)
                  .background(on ? JournalMood.color(m) : JournalMood.color(m).opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
              }
              .buttonStyle(.plain).help(JournalMood.label(m)).accessibilityLabel(JournalMood.label(m)).accessibilityAddTraits(on ? .isSelected : [])
            }
          }
        }
        VStack(alignment: .leading, spacing: 6) {
          Text("Energy").font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
          HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { e in
              Button { entry.energyLevel = entry.energyLevel == e ? nil : e } label: {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                  .fill((entry.energyLevel ?? 0) >= e ? Theme.warn : Theme.surface3)
                  .frame(width: 18, height: 8 + CGFloat(e) * 4)
                  .frame(height: 30, alignment: .bottom)
              }
              .buttonStyle(.plain).accessibilityLabel("Energy \(e)")
            }
          }
        }
        Spacer()
      }
      FlowLayout(spacing: 5) {
        ForEach(JournalMood.choices(entry.emotions), id: \.self) { e in
          let on = entry.emotions?.contains(e) ?? false
          Button {
            var list = entry.emotions ?? []
            if on { list.removeAll { $0 == e } } else { list.append(e) }
            entry.emotions = list.isEmpty ? nil : list
          } label: { Chip(text: e, symbol: on ? "checkmark" : nil, style: on ? .selected : .outlined) }
          .buttonStyle(RowButtonStyle(radius: 12))
        }
      }
    }
  }

  private var attachments: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Photos").font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
        Spacer()
        Button { attach() } label: { Label("Add photo", systemImage: "photo.badge.plus") }.buttonStyle(.ds(.ghost, size: .small))
      }
      if let names = entry.attachments, !names.isEmpty {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 8) {
            ForEach(names, id: \.self) { name in
              let url = store.attachmentsURL.appendingPathComponent(name)
              Group {
                if let img = ImageCache.thumbnail(url, maxPixel: 288) { Image(nsImage: img).resizable().scaledToFill() } else { Theme.surface2 }
              }
              .frame(width: 96, height: 72).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
              .contextMenu {
                Button("Remove", role: .destructive) { entry.attachments?.removeAll { $0 == name } }
              }
            }
          }
        }
      }
    }
  }

  /// Goal, task and event pickers as compact menu chips that wrap. Long titles truncate inside the chip;
  /// nothing here has an intrinsic width, so the sheet can never be pushed wider than its frame.
  private var links: some View {
    VStack(alignment: .leading, spacing: 10) {
      FlowLayout(spacing: 8, lineSpacing: 8) {
        JournalGoalPicker(selection: $entry.goalId)
        linkMenu("checklist", "Task", selection: entry.taskId.flatMap { id in store.tasks.first { $0.id == id }?.title }) {
          Button("No task") { entry.taskId = nil }
          ForEach(store.tasks.filter { env.calendar.isDate($0.completedAt ?? $0.dueDate ?? .distantPast, inSameDayAs: entry.date) || $0.id == entry.taskId }) { t in
            Button(t.title) { entry.taskId = t.id }
          }
        }
        linkMenu("calendar", "Event", selection: entry.eventTitle) {
          Button("No event") { entry.eventId = nil; entry.eventTitle = nil }
          ForEach(env.events.filter { !$0.isPrivate && $0.declinedOrCancelled != true && env.calendar.isDate($0.start, inSameDayAs: entry.date) }) { e in
            Button(e.title) { entry.eventId = e.id; entry.eventTitle = e.title }
          }
        }
      }
      HStack(spacing: 6) {
        Image(systemName: "number").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
        TextField("tags", text: $tagText).textFieldStyle(.plain).font(Theme.Font.ui).onSubmit(commitTags)
      }
      .padding(.horizontal, 10).frame(height: 28)
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      if let tags = entry.tags, !tags.isEmpty {
        FlowLayout(spacing: 6, lineSpacing: 6) {
          ForEach(tags, id: \.self) { tag in
            FilterChip(text: "#" + tag) { entry.tags = tags.count == 1 ? nil : tags.filter { $0 != tag } }
          }
        }
      }
    }
  }

  private func linkMenu<M: View>(_ symbol: String, _ empty: String, selection: String?, @ViewBuilder _ items: () -> M) -> some View {
    let shown = selection.map { $0.count > 34 ? String($0.prefix(33)) + "…" : $0 }
    return Menu {
      items()
    } label: {
      Label(shown ?? empty, systemImage: symbol).font(Theme.Font.ui).lineLimit(1)
    }
    .menuStyle(.borderlessButton).fixedSize()
    .controlFace()
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if !isNew {
        Button("Delete") {
          store.trash(entry.id, in: \.reflections, what: "Entry")
          ws.journalEditor = nil
        }
        .buttonStyle(.ds(.destructive))
      }
      Spacer()
      Text("\(MarkdownEditor.words(entry.text + " " + (entry.answers ?? [:]).values.joined(separator: " "))) words")
        .font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.faint)
      Button("Save") { save(); ws.journalEditor = nil }.buttonStyle(.ds(.primary)).keyboardShortcut("s", modifiers: .command)
    }
    .padding(.horizontal, 22).padding(.vertical, 12)
    .background(Theme.canvas.opacity(0.6))
  }

  private func answer(_ id: String) -> Binding<String> {
    Binding(get: { entry.answers?[id] ?? "" }, set: { v in
      var a = entry.answers ?? [:]
      a[id] = v.isEmpty ? nil : v
      entry.answers = a.isEmpty ? nil : a
    })
  }

  private func commitTags() {
    let new = tagText.split { $0 == " " || $0 == "," }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased() }
      .filter { !$0.isEmpty }
    entry.tags = Array(Set((entry.tags ?? []) + new)).sorted()
    tagText = ""
  }

  private func attach() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.allowsMultipleSelection = true
    guard panel.runModal() == .OK else { return }
    let fm = FileManager.default
    try? fm.createDirectory(at: store.attachmentsURL, withIntermediateDirectories: true)
    for url in panel.urls {
      let name = UUID().uuidString + "." + (url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased())
      do {
        try fm.copyItem(at: url, to: store.attachmentsURL.appendingPathComponent(name))
        entry.attachments = (entry.attachments ?? []) + [name]
      } catch { env.notice = "Couldn’t add the photo. " + error.localizedDescription }
    }
  }

  private var hasContent: Bool {
    !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(entry.answers ?? [:]).filter { $0.key != "prompt" }.isEmpty
      || entry.mood != nil || entry.energyLevel != nil || !(entry.emotions ?? []).isEmpty || !(entry.tags ?? []).isEmpty || !(entry.attachments ?? []).isEmpty
  }

  private func save() {
    if !tagText.isEmpty { commitTags() }
    // A new entry with nothing in it isn’t kept; an old one that was cleared is saved as it now is.
    let old = store.reflections.first { $0.id == entry.id }
    guard hasContent || old != nil else { return }
    if old != entry { store.upsert(entry, in: \.reflections) }
  }

  private func close() {
    save()
    ws.journalEditor = nil
  }
}

/// Settings → General: the custom template's prompts.
struct JournalTemplateSettings: View {
  @EnvironmentObject var store: DataStore
  @State private var text = ""
  var body: some View {
    FormRow("Custom journal template", divider: false) {
      TextField("One prompt per line", text: $text, axis: .vertical)
        .textFieldStyle(.plain).font(Theme.Font.ui).lineLimit(1...5).frame(width: 260)
        .multilineTextAlignment(.trailing)
        .onSubmit(save)
        .onDisappear(perform: save)
    }
    .onAppear { text = (store.settings.journalCustomPrompts ?? JournalTemplateInfo.defaultCustom).joined(separator: "\n") }
  }
  private func save() {
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    store.updateSettings { $0.journalCustomPrompts = lines.isEmpty ? nil : lines }
  }
}

/// Compact "Mon 23 Nov · 6:53 PM" button that opens a graphical date picker and a time field.
struct JournalDateButton: View {
  @Binding var date: Date
  /// false: a date-only button (task due dates, the New Event day).
  var showsTime = true
  @State private var open = false
  var body: some View {
    Button { open.toggle() } label: {
      HStack(spacing: 6) {
        Image(systemName: "calendar").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted)
        Text(TimeFormat.day(date) + (showsTime ? " · " + TimeFormat.time(date) : ""))
          .font(Theme.Font.number(12.5, .medium)).foregroundStyle(Theme.ink2)
      }
      .controlFace()
    }
    .buttonStyle(.plain).fixedSize()
    .popover(isPresented: $open, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: 10) {
        DatePicker("", selection: $date, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
        if showsTime {
        Divider()
        HStack {
          Text("Time").font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
          Spacer()
          DatePicker("", selection: $date, displayedComponents: .hourAndMinute).datePickerStyle(.field).labelsHidden().fixedSize()
        }
        }
        HStack {
          Button(showsTime ? "Now" : "Today") { date = showsTime ? AppClock.now : AppCalendar.today(now: AppClock.now) }.buttonStyle(.ds(.ghost, size: .small))
          Spacer()
          Button("Done") { open = false }.buttonStyle(.ds(.primary, size: .small)).keyboardShortcut(.defaultAction)
        }
      }
      .padding(14).frame(width: 250)
    }
  }
}

/// The editor and quick composer edit a draft, so linking never mutates the goal or its tasks.
struct JournalGoalPicker: View {
  @EnvironmentObject private var store: DataStore
  @Binding var selection: UUID?
  @State private var picking = false

  var body: some View {
    let goal = store.goal(selection)
    Button { picking = true } label: {
      HStack(spacing: 6) {
        if let goal { GoalDot(goal: goal) }
        else { Image(systemName: "target").foregroundStyle(Theme.muted) }
        Text(goal?.title ?? "Goal").font(Theme.Font.ui).foregroundStyle(Theme.ink2).lineLimit(1)
        Image(systemName: "chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
      }
      .controlFace().frame(maxWidth: 210)
    }
    .buttonStyle(.plain).help(goal?.title ?? "Link to goal")
    .popover(isPresented: $picking) {
      VStack(alignment: .leading, spacing: 8) {
        SectionHeader(title: "Link to goal").padding(.horizontal, 8)
        ScrollView {
          LazyVStack(spacing: 2) {
            row(nil)
            ForEach(store.goals) { row($0) }
          }
        }
        .frame(height: min(300, CGFloat(store.goals.count + 1) * 30))
      }
      .padding(8).frame(width: 260).doBearAppearance()
    }
  }

  private func row(_ goal: Goal?) -> some View {
    Button {
      selection = goal?.id
      picking = false
    } label: {
      HStack(spacing: 8) {
        if let goal { GoalDot(goal: goal) }
        else { Image(systemName: "minus.circle").foregroundStyle(Theme.muted).frame(width: 18) }
        Text(goal?.title ?? "No goal").font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
        Spacer(minLength: 4)
        if goal?.id == selection { Image(systemName: "checkmark").font(Theme.Font.check) }
      }
      .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(radius: 6))
    .help(goal?.title ?? "No goal")
  }
}
