import SwiftUI

/// One row of a `CardMenu`.
enum CardChoice {
  case pick(String, on: Bool = false, act: () -> Void)
  case heading(String)
  case divider
}

/// A drop-down for the floating cards (Block ended, the session result, the start window). Those float over another
/// app's full screen, where macOS opens a real menu on the desktop behind it, out of sight. A popover belongs to its
/// card, so it always shows.
struct CardMenu<Label: View>: View {
  let choices: [CardChoice]
  @ViewBuilder var label: Label
  @State private var open = false

  var body: some View {
    Button { open.toggle() } label: { label }
      .buttonStyle(.ds(.secondary, size: .small))
      .popover(isPresented: $open, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(choices.indices, id: \.self) { row(choices[$0]) }
        }
        .padding(6).frame(minWidth: 170).fixedSize().doBearAppearance()
      }
  }

  @ViewBuilder private func row(_ choice: CardChoice) -> some View {
    switch choice {
    case .pick(let title, let on, let act):
      Button {
        open = false
        // The choice may close the card, so the list goes first.
        DispatchQueue.main.async(execute: act)
      } label: {
        HStack(spacing: 12) {
          Text(title).font(Theme.Font.ui).foregroundStyle(Theme.ink)
          Spacer(minLength: 0)
          if on { Image(systemName: "checkmark").font(Theme.Font.check) }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
      }
      .buttonStyle(RowButtonStyle(radius: 6))
      .accessibilityAddTraits(on ? .isSelected : [])
    case .heading(let title):
      Text(title).font(Theme.Font.caption).foregroundStyle(Theme.muted).padding(.horizontal, 8).padding(.vertical, 4)
    case .divider: Hairline().padding(.vertical, 4)
    }
  }
}
