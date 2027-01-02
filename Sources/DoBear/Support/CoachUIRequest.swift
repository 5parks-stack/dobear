import SwiftUI
import DoBearAI
import DoBearCore
import DoBearPlanner

@MainActor
final class CoachUIRequest: ObservableObject {
    @Published var preview: GatewayPreview?
    @Published var error: String?
    @Published var busy = false
    private var completion: ((SkillResult) -> Void)?

    func prepare(_ skill: CoachSkill, env: AppEnvironment, words: String = "",
                 history: [CoachTurn] = [], interval: DateInterval? = nil,
                 candidates: [CandidateSlot]? = nil, automatic: CoachAction? = nil, facts: [CoachFact] = [], review: [ReviewAnswer] = [],
                 completion: @escaping (SkillResult) -> Void) {
        guard env.coach.isEnabled, !busy else { return }
        var input = CoachInput(data: env.store.data); input.now = AppClock.now
        input.events = skill.scheduling ? env.busyForCoach(interval ?? env.plannerInput.interval) : env.calendarEvents
        input.facts = facts
        input.review = review
        if automatic == .morning { input.scope = CoachScope(shares: [.tasks, .goals, .schedule], range: .today) }
        input.interval = interval
        input.seasonID = env.displayedSeason?.id
        input.words = words
        input.history = history
        input.goalStatuses = env.trajectories().mapValues(\.status)
        if automatic == nil && [.planWeek, .replanDay, .coachChat].contains(skill) {
            var snapshot = env.plannerInput
            if let interval { snapshot.interval = interval }
            let plan = PlannerService(preferences: snapshot.preferences, calendar: snapshot.calendar, now: snapshot.now) { _ in snapshot }
        .plan(.range(snapshot.interval), skill == .coachChat ? .fill : .pick)
            input.candidates = plan.changeSet.ops.compactMap { op in
                guard let block = op.after, let task = block.taskId,
                      let item = snapshot.tasks.first(where: { $0.id == task }),
                      block.minutes >= (item.routine?.minutes ?? TaskRules.remainingMinutes(item)) else { return nil }
                return CandidateSlot(taskID: task, blockID: op.before?.id,
                                     window: DateInterval(start: block.start, end: block.end))
            }
        }
        if let candidates { input.candidates = candidates }
        self.completion = completion
        let payload = env.coach.preview(skill: skill, input: input)
        let action = automatic ?? CoachAction(skill: skill)
        if action?.allowed(env.store.settings.ai) != true { preview = payload }
        else { send(payload, env: env) }
    }

    func send(_ payload: GatewayPreview, env: AppEnvironment) {
        preview = nil
        busy = true
        Task {
            defer { busy = false; completion = nil }
            do {
                let result = try await env.coach.send(payload)
                env.store.mutate(undoable: false) { $0.aiLog.append(result.log) }
                completion?(result)
            } catch let failure as CoachSendFailure {
                env.store.mutate(undoable: false) { $0.aiLog.append(failure.log) }
                let detail = failure.localizedDescription
                switch payload.destination {
                case .lmStudio where (failure.underlying as NSError).domain == NSURLErrorDomain:
                    error = "Start LM Studio’s server and load a model. " + detail
                case .claudeCode where detail.localizedCaseInsensitiveContains("auth") || detail.localizedCaseInsensitiveContains("login") || detail.localizedCaseInsensitiveContains("sign"):
                    error = "Run claude in Terminal to sign in. " + detail
                case .codex where detail.localizedCaseInsensitiveContains("auth") || detail.localizedCaseInsensitiveContains("login"):
                    error = "Run codex login in Terminal. " + detail
                default: error = detail
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct CoachRequestPresentation: ViewModifier {
    @ObservedObject var request: CoachUIRequest
    @EnvironmentObject var env: AppEnvironment
    @State private var editing = false
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { request.preview != nil }, set: {
            if !$0 { request.preview = nil }
        })) {
            if let payload = request.preview {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        CoachMark()
                        Text("Check what gets sent").font(Theme.Font.title)
                        Spacer()
                        ProviderMark(provider: payload.destination)
                        Text(payload.destination.displayName).font(Theme.Font.uiMedium)
                        IconButton("xmark", label: "Close", size: 24) { request.preview = nil }
                    }
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("What’s shared").font(Theme.Font.uiStrong)
                            ForEach(payload.sharedSummary.indices, id: \.self) { Text(payload.sharedSummary[$0]) }
                            if !payload.hiddenItems.isEmpty {
                                Divider()
                                Label("Hidden", systemImage: "eye.slash").font(Theme.Font.uiStrong)
                                Text(payload.hiddenItems.joined(separator: ", ")).foregroundStyle(.secondary)
                            }
                            Divider()
                            DisclosureGroup("Show full text") {
                                Text(verbatim: payload.rawPrompt).font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Button("Edit what’s shared") { editing = true }
                        Spacer()
                        Button("Cancel") { request.preview = nil }
                        Button("Send") { request.send(payload, env: env) }
                            .buttonStyle(.ds(.primary))
                    }
                }.padding(24).frame(width: 540, height: 440)
                .onExitCommand { request.preview = nil }
                .sheet(isPresented: $editing, onDismiss: { request.preview = nil }) {
                    VStack {
                        SettingsView(pane: "Coach")
                        Button("Done") { editing = false }
                    }.padding()
                }
            }
        }.alert("Coach", isPresented: Binding(get: { request.error != nil }, set: {
            if !$0 { request.error = nil }
        })) { Button("OK") {} } message: { Text(request.error ?? "") }
    }
}

struct CoachThinking: View {
    @ObservedObject var coach: CoachService
    static func phrase(_ thinking: String?) -> String {
        guard let thinking else { return "Starting…" }
        return "I’m " + thinking.prefix(1).lowercased() + thinking.dropFirst()
    }
    var body: some View {
        HStack { CoachMark(mood: .for(context: .thinking), headphones: CoachMood.headphones(for: .thinking), animating: true); Text(Self.phrase(coach.thinking)) }
            .foregroundStyle(Theme.accent).accessibilityAddTraits(.updatesFrequently)
    }
}
