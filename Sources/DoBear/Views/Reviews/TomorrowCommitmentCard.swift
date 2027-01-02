import SwiftUI
import DoBearCore
import DoBearPlanner

struct TomorrowCommitmentCard: View {
    let input: PlanningInput
    let top: UUID?
    let propose: (ChangeSet) -> Void
    @State private var expanded: UUID?

    var body: some View {
        let load = DailyCommitment(input: input, top: top)
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                if load.shortfall > 0 {
                    Text("\(TimeFormat.duration(minutes: load.shortfall)) too much. Move something.")
                        .font(Theme.Font.uiStrong).foregroundStyle(Theme.warnText)
                } else {
                    Text(load.free > load.unplaced ? "\(TimeFormat.duration(minutes: load.free - load.unplaced)) free after everything planned" : "No free time after everything planned")
                        .font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
                }
                ForEach(load.repeated) { block in
                    Hairline()
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded == block.id },
                        set: { expanded = $0 ? block.id : nil }
                    )) {
                        if expanded == block.id {
                            FlowLayout(spacing: 8) {
                                option("Split into steps", .split, block, load)
                                option("Drop from tomorrow", .drop, block, load)
                                option("Defer", .later, block, load)
                            }.padding(.top, 8)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(block.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
                            Text(block.carryCount == 1 ? "Moved once" : "Moved \(block.carryCount ?? 0) times")
                                .font(Theme.Font.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func option(_ title: String, _ action: DailyCommitment.Action, _ block: Block, _ load: DailyCommitment) -> some View {
        if let proposal = load.proposal(action, block: block) {
            Button(title) { propose(proposal) }.buttonStyle(.ds(.secondary, size: .small))
        }
    }
}
