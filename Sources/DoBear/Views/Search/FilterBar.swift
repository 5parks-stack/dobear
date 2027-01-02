import DoBearCore
import DoBearPlanner
import SwiftUI

/// Token helpers shared by every filter bar. Chips are stored as raw query tokens (`due:today`, `#deep`).
enum FilterTokens {
  /// Category of a token: tokens in the same single-value category replace each other.
  static func category(_ token: String) -> String {
    let t = token.lowercased()
    if t.hasPrefix("#") { return "#" + t }
    for key in ["due", "on", "scheduled", "sched", "goal", "is", "has", "type", "energy", "mood", "template", "dur", "duration"] {
      if t.hasPrefix(key + ":") || t.hasPrefix(key + "<") || t.hasPrefix(key + ">") {
        // Multi-value categories keep each value.
        return ["is", "has", "type", "goal"].contains(key) ? t : (key == "sched" || key == "scheduled" ? "on" : key)
      }
    }
    return t
  }
  static func adding(_ token: String, to chips: [String]) -> [String] {
    let c = category(token)
    var out = chips.filter { category($0) != c }
    out.append(token)
    return out
  }
  /// What a chip says: the goal's own name, and the words the menus use for moods and entry types.
  static func label(_ token: String, goals: [Goal] = [], now: Date = AppClock.now) -> String {
    let t = token.lowercased(), value = String(t.drop { $0 != ":" }.dropFirst())
    if t.hasPrefix("goal:"), let g = goals.first(where: { goalToken($0) == t }) { return "Goal: " + g.title.menuTitle(28) }
    if t.hasPrefix("mood:"), let m = Int(value), (1...5).contains(m) { return "Mood: " + JournalMood.label(m) }
    if t.hasPrefix("template:"), let k = JournalTemplate(rawValue: value) { return JournalTemplateInfo.title(k) }
    return SearchQuery.parse(token, now: now, calendar: AppCalendar.current).tokens.first?.label ?? token
  }
  static func split(_ query: String, now: Date = AppClock.now) -> (chips: [String], text: String) {
    var chips: [String] = [], words: [String] = []
    for w in query.split(whereSeparator: \.isWhitespace).map(String.init) {
      if SearchQuery.isToken(w, now: now) { chips.append(w) } else { words.append(w) }
    }
    return (chips, words.joined(separator: " "))
  }
  static func goalToken(_ goal: Goal) -> String {
    "goal:" + goal.title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
  }
}

/// Combinable filter chips plus an Add-filter menu and an optional sort menu.
struct FilterBar: View {
  @Binding var chips: [String]
  var sort: Binding<SearchSort>? = nil
  /// Which menus to offer.
  var kinds: [SearchKind] = SearchKind.chips
  var journal = false
  var onSave: (() -> Void)? = nil
  @EnvironmentObject var store: DataStore
  @State private var customDue = false
  @State private var customOn = false
  @State private var sortOpen = false

  var body: some View {
    HStack(spacing: 6) {
      FlowLayout(spacing: 6) {
        ForEach(chips, id: \.self) { token in
          FilterChip(text: FilterTokens.label(token, goals: store.goals), tone: tone(token)) {
            withAnimation(DS.animation(Theme.Motion.snappy)) { chips.removeAll { $0 == token } }
          }
        }
        // The custom date-range pickers open from the Add menu they were chosen in, not mid-bar.
        addMenu
          .popover(isPresented: $customDue, arrowEdge: .bottom) { RangePicker(prefix: "due") { add($0); customDue = false } }
          .popover(isPresented: $customOn, arrowEdge: .bottom) { RangePicker(prefix: "on") { add($0); customOn = false } }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let onSave, !chips.isEmpty {
        Button("Save list", action: onSave).buttonStyle(.ds(.ghost, size: .small))
      }
      if let sort {
        Button { sortOpen.toggle() } label: {
          HStack(spacing: 4) {
            Image(systemName: "arrow.up.arrow.down").font(.system(size: 10, weight: .semibold))
            Text(sort.wrappedValue.title).font(Theme.Font.bodyMedium)
          }
          .foregroundStyle(Theme.muted)
          .padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .help("Sort and filter")
        .popover(isPresented: $sortOpen, arrowEdge: .bottom) {
          FilterPopover(sort: sort, chips: $chips, sorts: SearchSort.allCases)
        }
      }
    }
  }

  private func tone(_ token: String) -> Color? {
    let t = token.lowercased()
    if t.hasPrefix("goal:") {
      let term = String(t.dropFirst(5))
      return store.goals.first { FilterTokens.goalToken($0) == "goal:" + term || $0.title.lowercased().hasPrefix(term) }
        .map { Theme.goal($0.colorIndex).solid }
    }
    return nil
  }

  private func add(_ token: String) {
    withAnimation(DS.animation(Theme.Motion.snappy)) { chips = FilterTokens.adding(token, to: chips) }
  }

  private var addMenu: some View {
    Menu {
      Menu("Type") {
        ForEach(kinds) { k in Button(k.singular) { add("type:" + k.rawValue) } }
      }
      if !store.goals.isEmpty {
        Menu("Goal") {
          ForEach(store.goals) { g in Button(g.title) { add(FilterTokens.goalToken(g)) } }
        }
      }
      if journal {
        Menu("Mood") { ForEach(1...5, id: \.self) { m in Button(JournalMood.label(m)) { add("mood:\(m)") } } }
        Menu("Template") {
          ForEach(JournalTemplate.allCases) { t in Button(JournalTemplateInfo.title(t)) { add("template:" + t.rawValue) } }
        }
      } else {
        Menu("Due") {
          ForEach(DateRange.presets, id: \.self) { r in Button(r.label) { add("due:" + r.token) } }
          Divider()
          Button("Custom range…") { customDue = true }
        }
        Menu("Scheduled") {
          ForEach(DateRange.presets.filter { $0 != .overdue && $0 != .none }, id: \.self) { r in Button(r.label) { add("on:" + r.token) } }
          Divider()
          Button("Custom range…") { customOn = true }
        }
        Menu("Status") {
          ForEach(["open", "done", "scheduled", "unscheduled", "overdue"], id: \.self) { s in Button(s.capitalized) { add("is:" + s) } }
        }
        Button("Has reminder") { add("has:reminder") }
        Button("Has notes") { add("has:notes") }
        Menu("Duration") {
          Button("15 min or less") { add("dur<=15") }
          Button("30 min or less") { add("dur<=30") }
          Button("1 hour or more") { add("dur>=60") }
          Button("2 hours or more") { add("dur>=120") }
        }
        Menu("Energy") {
          ForEach(EnergyTag.allCases, id: \.self) { e in Button(e.displayName) { add("energy:" + e.rawValue) } }
        }
      }
      let tags = Set(store.tasks.flatMap(\.tags) + store.reflections.flatMap { $0.tags ?? [] }).sorted()
      if !tags.isEmpty {
        Menu("Tag") { ForEach(tags, id: \.self) { t in Button("#" + t) { add("#" + t) } } }
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "line.3.horizontal.decrease").font(.system(size: 10, weight: .semibold))
        Text(chips.isEmpty ? "Filter" : "Add").font(Theme.Font.bodyMedium)
      }
    }
    .menuStyle(.button).buttonStyle(.ds(.secondary)).menuIndicator(.hidden).fixedSize()
  }
}

/// A removable filter chip.
struct FilterChip: View {
  let text: String
  var tone: Color? = nil
  let remove: () -> Void
  @State private var hovering = false
  var body: some View {
    HStack(spacing: 5) {
      if let tone { GoalDot(color: tone, size: 7) }
      Text(text).font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink).lineLimit(1)
      Button(action: remove) {
        Image(systemName: "xmark").font(Theme.Font.inlineClose).foregroundStyle(hovering ? Theme.ink : Theme.muted)
          .frame(width: 20, height: 24).contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityLabel("Remove \(text)")
    }
    .padding(.leading, 9).padding(.trailing, 2).frame(height: 24)
    .background(Theme.surface3, in: Capsule())
    .onHover { hovering = $0 }
  }
}

/// Custom date range for Due or Scheduled.
private struct RangePicker: View {
  let prefix: String
  let done: (String) -> Void
  @State private var from = AppClock.now
  @State private var to = AppClock.now.addingTimeInterval(6 * 86_400)
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      DatePicker("From", selection: $from, displayedComponents: .date)
      DatePicker("To", selection: $to, displayedComponents: .date)
      HStack {
        Spacer()
        Button("Apply") {
          done(prefix + ":" + DateRangeToken.iso(from) + ".." + DateRangeToken.iso(to))
        }
        .buttonStyle(.ds(.primary, size: .small))
      }
    }
    .font(Theme.Font.ui)
    .padding(14).frame(width: 260).doBearAppearance()
  }
}

enum DateRangeToken {
  private static let formatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()
  static func iso(_ d: Date) -> String { formatter.string(from: d) }
}

/// A plain search well used on list screens.
struct SearchField: View {
  @Binding var text: String
  var prompt = "Search"
  var width: CGFloat? = 220
  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
      TextField(prompt, text: $text).textFieldStyle(.plain).font(Theme.Font.ui)
      if !text.isEmpty {
        Button { text = "" } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, 10).frame(width: width, height: 28)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.line2))
  }
}
