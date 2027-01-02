import DoBearCore
import DoBearFocus
import SwiftUI

/// Every app on this Mac, with its own icon, to tick for blocking. Used by setup, block lists and Start focus.
struct AppPicker: View {
  @Binding var preset: BlockPreset
  /// nil while the Mac's apps are still being read.
  let apps: [InstalledApp]?
  var height: CGFloat = 240
  var onSearching: (Bool) -> Void = { _ in }
  @State var filter = AppFilter.suggested
  @State private var search = ""
  @FocusState private var searching: Bool

  private var list: AppPickerList {
    AppPickerList(apps: (apps ?? []).map(\.entry), blocked: preset.apps, names: preset.appNames,
                  ownID: Bundle.main.bundleIdentifier, loaded: apps != nil)
  }

  var body: some View {
    let list = list
    let rows = list.rows(filter, search: search)
    let icons = Dictionary((apps ?? []).map { ($0.id, $0.icon) }, uniquingKeysWith: { a, _ in a })
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.faint)
          TextField("", text: $search, prompt: Text("Search apps").foregroundStyle(Theme.faint))
            .textFieldStyle(.plain).font(.system(size: 13)).focusEffectDisabled().focused($searching)
            .accessibilityLabel("Search apps")
        }
        .padding(.horizontal, 12).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.canvas))
        if case .group = filter, search.isEmpty {
          let inGroup = list.rows(filter)
          let all = inGroup.allSatisfy { preset.apps.contains($0.id) }
          Button(all ? "Unblock all" : "Block all") { preset.setBlocked(inGroup, !all) }
            .buttonStyle(OBChipStyle())
        }
      }
      FlowLayout(spacing: 4, lineSpacing: 4) {
        ForEach(list.filters, id: \.self) { f in
          let on = f == filter
          Button { filter = f } label: {
            HStack(spacing: 4) {
              Text(Self.title(f))
              if apps != nil { Text("\(list.count(f))").monospacedDigit().foregroundStyle(Theme.muted) }
            }
            .font(.system(size: 12, weight: on ? .semibold : .medium)).foregroundStyle(on ? Theme.ink : Theme.ink2)
            .padding(.horizontal, 9).frame(height: 26)
            .background(Capsule().fill(Theme.ink.opacity(on ? 0.08 : 0)))
            .contentShape(Capsule())
          }
          .buttonStyle(OBPressStyle()).accessibilityAddTraits(on ? .isSelected : [])
        }
      }
      ScrollView {
        if let message = message(rows) {
          Text(message).font(.system(size: 13)).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        } else {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
            ForEach(rows) { row($0, icon: icons[$0.id]) }
          }
          .padding(1)
        }
      }
      .frame(height: height)
      .id(filter)
    }
    .onChange(of: searching) { onSearching(searching) }
    .onDisappear { onSearching(false) }
  }

  static func title(_ filter: AppFilter) -> String {
    switch filter {
    case .suggested: "Suggested"
    case .all: "All"
    case .group(let group): group.label
    }
  }

  private func message(_ rows: [AppEntry]) -> String? {
    if apps == nil { return "Finding your apps…" }
    if !rows.isEmpty { return nil }
    let query = search.trimmingCharacters(in: .whitespaces)
    if !query.isEmpty { return "No app called “\(query)” on this Mac." }
    return "No common distracting apps found. Choose All or search to add any app."
  }

  private func row(_ app: AppEntry, icon: NSImage?) -> some View {
    let on = preset.apps.contains(app.id)
    return Button { preset.setBlocked([app], !on) } label: {
      HStack(spacing: 8) {
        Image(nsImage: icon ?? AppIcons.generic).resizable().interpolation(.high).frame(width: 24, height: 24)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 0) {
          Text(app.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
          if !app.installed { Text("Not installed").font(.system(size: 11)).foregroundStyle(Theme.muted) }
        }
        Spacer(minLength: 0)
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 14)).foregroundStyle(on ? Theme.ink : Theme.line2)
      }
      .padding(.horizontal, 8).frame(height: 40)
      .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.ink.opacity(on ? 0.07 : 0)))
      .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
        .strokeBorder(on ? Theme.ink.opacity(0.55) : Theme.line, lineWidth: on ? 1.5 : 1))
      .contentShape(Rectangle())
    }
    .buttonStyle(OBPressStyle())
    .help(app.name)
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// Says why sites might not be blocked, wherever a list's websites are edited outside setup.
struct ExtensionNote: View {
  @ObservedObject var pairing: BrowserPairing

  var body: some View {
    if !pairing.paired {
      Text("Websites are only blocked with the DoBear Blocker extension for Chrome.")
        .font(Theme.Font.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
  }
}
