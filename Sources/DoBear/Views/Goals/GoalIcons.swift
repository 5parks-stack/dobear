import DoBearCore
import SwiftUI

/// The goal's SF Symbol: the picked one, else a default from the title keywords, else "target".
func goalSymbol(for goal: Goal) -> String { GoalSymbols.symbol(for: goal) }

/// Goal icon chip: pale goal tint background, goal ink symbol. Reusable anywhere a goal is shown
/// (goal rows, sidebar, task rows, Today, Insights, calendar tiles).
struct GoalIconChip: View {
  let symbol: String
  let colorIndex: Int
  var size: CGFloat = 24
  init(goal: Goal, size: CGFloat = 24) {
    self.symbol = goalSymbol(for: goal)
    self.colorIndex = goal.colorIndex
    self.size = size
  }
  init(symbol: String, colorIndex: Int, size: CGFloat = 24) {
    self.symbol = symbol
    self.colorIndex = colorIndex
    self.size = size
  }
  var body: some View {
    let palette = Theme.goal(colorIndex)
    Image(systemName: symbol)
      .font(.system(size: size * 0.5, weight: .medium))
      .foregroundStyle(palette.text)
      .frame(width: size, height: size)
      .background(palette.surface, in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
      .accessibilityHidden(true)
  }
}

/// The goal editor's icon button: shows the chip, opens a grid of curated symbols.
struct GoalSymbolPicker: View {
  @Binding var goal: Goal
  @State private var open = false
  var body: some View {
    Button { open = true } label: { GoalIconChip(goal: goal, size: 34) }
      .buttonStyle(.plain).pointerStyle(.link)
      .help("Icon")
      .accessibilityLabel("Icon")
      .popover(isPresented: $open, arrowEdge: .bottom) { grid.doBearAppearance() }
  }

  private var grid: some View {
    let current = goalSymbol(for: goal)
    let palette = Theme.goal(goal.colorIndex)
    return VStack(alignment: .leading, spacing: 10) {
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 8), spacing: 6) {
        ForEach(GoalSymbols.curated, id: \.self) { s in
          Button {
            goal.symbol = s
            open = false
          } label: {
            Image(systemName: s)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(s == current ? palette.text : Theme.ink2)
              .frame(width: 30, height: 30)
              .background(s == current ? palette.surface : Theme.surface2,
                          in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          }
          .buttonStyle(.plain).pointerStyle(.link)
          .help(s)
          .accessibilityLabel(s)
        }
      }
      if goal.symbol != nil {
        LinkButton(title: "Use default") {
          goal.symbol = nil
          open = false
        }
      }
    }
    .padding(12)
  }
}
