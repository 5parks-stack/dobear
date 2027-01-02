import SwiftUI

/// Forms show only what's needed to save; the rest sits behind "More options".
/// Settings → General → "Show all fields" opens every one of these by default.
enum FormPrefs {
  static let showAllKey = "forms.showAllFields"
  static var showAll: Bool { UserDefaults.standard.bool(forKey: showAllKey) }
}

/// A collapsed "More options" row. Starts open when `startOpen` (the item already uses one of these fields)
/// or when "Show all fields" is on. The toggle is per form instance and is not remembered.
struct MoreOptions<Content: View>: View {
  var startOpen = false
  @Binding var isOpen: Bool?
  @ViewBuilder var content: () -> Content
  @AppStorage(FormPrefs.showAllKey) private var showAll = false

  init(startOpen: Bool = false, isOpen: Binding<Bool?> = .constant(nil), @ViewBuilder content: @escaping () -> Content) {
    self.startOpen = startOpen
    self._isOpen = isOpen
    self.content = content
  }

  @State private var local: Bool?
  private var open: Bool { isOpen ?? local ?? (showAll || startOpen) }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button {
        let next = !open
        withAnimation(DS.animation(Theme.Motion.snappy)) {
          if isOpen != nil { isOpen = next } else { local = next }
        }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").font(Theme.Font.chevron)
            .rotationEffect(.degrees(open ? 90 : 0))
          Text(open ? "Fewer options" : "More options").font(Theme.Font.bodyMedium)
        }
        .foregroundStyle(Theme.muted)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).pointerStyle(.link)
      .accessibilityLabel(open ? "Fewer options" : "More options")
      if open { content().transition(.opacity) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The settings switch.
struct ShowAllFieldsRow: View {
  @AppStorage(FormPrefs.showAllKey) private var showAll = false
  var body: some View { FormRow("Show all fields") { DSSwitch(isOn: $showAll) } }
}

/// "Not doing this season", one item per line. Shared by setup, New season and the weekly review.
struct NotDoingField: View {
  @Binding var text: String
  var titled = true
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if titled { Text("Not doing this season").font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink) }
      TextField("Not doing this season", text: $text, prompt: Text("One per line: new side projects, work after 8 pm"), axis: .vertical)
        .textFieldStyle(.plain).labelsHidden().lineLimit(2...6).padding(10)
        .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
