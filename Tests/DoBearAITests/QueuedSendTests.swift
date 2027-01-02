import DoBearCore
import XCTest

@testable import DoBearAI

private final class OneReply: SealedProvider, @unchecked Sendable {
  let kind: AIProviderKind = .codex
  var ready = true
  func status() async -> ProviderStatus { ProviderStatus(available: ready, detail: "Sign in") }
  func complete(_ request: SealedRequest) async throws -> String { #"{"title":"Steady","body":"This season stays on track."}"# }
}

final class QueuedSendTests: XCTestCase {
  @MainActor func testStatusOnlyChecksAnEnabledSelectedProvider() async {
    let box = Box(AppData())
    let service = CoachService(data: { box.data }, providers: { settings in
      XCTAssertTrue(settings.enabled)
      return [OneReply()]
    })
    let off = await service.providerStatuses()
    XCTAssertTrue(off.isEmpty)
    box.data.settings.ai = AISettings(enabled: true, provider: .claudeCode)
    let other = await service.providerStatuses()
    XCTAssertTrue(other.isEmpty)
    box.data.settings.ai.provider = .codex
    let selected = await service.providerStatuses()
    XCTAssertEqual(selected[.codex]?.available, true)
  }

  @MainActor func testKeptPreviewSurvivesOtherEditsButNotSettingsChanges() async throws {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex)
    let box = Box(d)
    let service = CoachService(data: { box.data }, providers: { _ in [OneReply()] })
    let input = CoachInput(data: d)
    let p = service.preview(skill: .draftManifesto, input: input)
    service.keep(p)
    box.data.tasks.append(TaskItem(title: "Calendar fixing meanwhile"))  // the owner keeps working
    let r = try await service.send(p)
    XCTAssertTrue(r.message.contains("on track"))

    let q = service.preview(skill: .draftManifesto, input: input)
    service.keep(q)
    box.data.settings.ai.provider = .claudeCode  // provider changed: approval no longer matches
    do { _ = try await service.send(q); XCTFail("should refuse") } catch {}
  }
}

private final class Box: @unchecked Sendable { var data: AppData; init(_ d: AppData) { data = d } }

extension QueuedSendTests {
  @MainActor func testExplicitSetup() async {
    for ready in [true, false] {
      let box = Box(AppData())
      let fake = OneReply()
      fake.ready = ready
      let service = CoachService(data: { box.data }, providers: { settings in
        XCTAssertEqual(settings.provider, .codex)
        XCTAssertFalse(settings.enabled)
        return [fake]
      })
      let reason = await service.setUp(.codex) { change in change(&box.data.settings.ai) }
      XCTAssertEqual(reason, ready ? nil : "Sign in")
      XCTAssertEqual(box.data.settings.ai.enabled, ready)
      XCTAssertEqual(box.data.settings.ai.needsSetup, !ready)
    }
  }
}
