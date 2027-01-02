import DoBearCore
import XCTest

@testable import DoBearAI

final class ManifestoTests: XCTestCase {
  private let courses = ["Introductory Astronomy", "History of Music", "Garden Design",
                         "Maps & Navigation", "Conversational Italian"]

  private func seasonData(privateTitle: String? = nil, labelsOnly: Bool = false, goalsLevel: ShareLevel = .full) -> (AppData, Season) {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex,
                               sharing: [.goals: goalsLevel, .tasks: .basic, .calendar: .basic, .focusEnergy: .basic], labelsOnly: labelsOnly)
    let start = Date(timeIntervalSince1970: 1_795_000_000)
    let season = Season(title: "Season 1", start: start, end: start.addingTimeInterval(21 * 86400))
    d.seasons = [season]
    d.goals = courses.map { var g = Goal(seasonId: season.id, title: $0); g.why = "For the spring exhibition"; return g }
    d.goals.append(Goal(seasonId: season.id, title: "Admin", isSupportArea: true))
    if let privateTitle {
      var g = Goal(seasonId: season.id, title: privateTitle, isPrivate: true)
      g.why = "Secret reason nobody sees"
      d.goals.append(g)
      d.habits = [Habit(title: "Private ritual", goalId: g.id, schedule: .daily)]
    }
    d.habits = (d.habits ?? []) + [Habit(title: "Workout", schedule: .timesPerWeek, timesPerWeek: 5)]
    return (d, season)
  }

  private func prompt(_ d: AppData, _ season: Season) -> GatewayPreview {
    var input = CoachInput(data: d)
    input.seasonID = season.id
    input.now = season.start.addingTimeInterval(86400)
    return ContextGateway.preview(skill: .draftManifesto, input: input)
  }

  // MARK: Prompt builder

  func testPromptCarriesTitlesWhysHabitsAndDates() {
    let (d, season) = seasonData()
    let p = prompt(d, season)
    let raw = p.rawPrompt
    for title in courses { XCTAssertTrue(raw.contains(title), title) }
    XCTAssertTrue(raw.contains(#""why":"For the spring exhibition""#))
    XCTAssertTrue(raw.contains(#""cadence":"5×\/week""#) || raw.contains(#""cadence":"5×/week""#))
    XCTAssertTrue(raw.contains("\"season\""))
    XCTAssertFalse(raw.contains("Admin"), "support areas stay out of the season letter")
    XCTAssertFalse(raw.contains("\"priority\""), "titles and why text only")
    XCTAssertTrue(raw.contains(#"{"title":"...","lead":"...","body":"..."}"#))
    XCTAssertTrue(raw.contains("A complete reply, written for an example season"))
    XCTAssertTrue(p.sharedSummary.contains { $0.hasPrefix("Habits: Workout") })
  }

  func testPrivateGoalsAndTheirHabitsAreNeverSent() {
    let (d, season) = seasonData(privateTitle: "Secret Novel")
    let p = prompt(d, season)
    XCTAssertFalse(p.rawPrompt.contains("Secret Novel"))
    XCTAssertFalse(p.rawPrompt.contains("Secret reason"))
    XCTAssertFalse(p.rawPrompt.contains("Private ritual"))
    XCTAssertTrue(p.hiddenItems.contains("Secret Novel"))
    // The long example hints at other goals, so it is dropped whenever anything is private.
    XCTAssertFalse(p.rawPrompt.contains("A complete reply, written for an example season"))
  }

  func testPrivateGoalIdsSettingAndSharingLevels() {
    var (d, season) = seasonData()
    _ = season
    let hidden = d.goals[2]
    d.settings.ai.privateGoalIds = [hidden.id]
    XCTAssertFalse(prompt(d, season).rawPrompt.contains(hidden.title))
    // Basic goal sharing: titles only, no why text.
    let (basic, s2) = seasonData(goalsLevel: .basic)
    XCTAssertFalse(prompt(basic, s2).rawPrompt.contains("\"why\":"))
    // Labels only: codes, no titles, no why text, no example letter.
    let (coded, s3) = seasonData(labelsOnly: true)
    let raw = prompt(coded, s3).rawPrompt
    XCTAssertFalse(raw.contains("Garden Design"))
    XCTAssertFalse(raw.contains("\"why\":"))
    XCTAssertTrue(raw.contains("\"G1\""))
  }

  // MARK: Decoding

  private func decode(_ reply: String) throws -> SkillResult {
    let (d, season) = seasonData()
    let p = prompt(d, season)
    let log = AIRequestLogEntry(skill: "draftManifesto", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "ok")
    return try SkillValidator.decode(reply, preview: p, log: log)
  }

  func testDecodesTitleLeadAndBody() throws {
    let reply = #"{"title":"A mind I can rely on","lead":"I want to think more clearly.","body":"First paragraph.\n\nSecond paragraph."}"#
    let m = try XCTUnwrap(decode(reply).manifesto)
    XCTAssertEqual(m.title, "A mind I can rely on")
    XCTAssertEqual(m.lead, "I want to think more clearly.")
    XCTAssertEqual(ManifestoWriter.paragraphs(m.body), ["First paragraph.", "Second paragraph."])
    XCTAssertTrue(m.draftedByCoach)
  }

  func testMissingLeadFallsBackToFirstSentenceAndListMarkersAreStripped() throws {
    let reply = "Here you go:\n```json\n" + #"{"title":"\"Season\"","body":"I want this. And that.\n\n- A stray bullet line."}"# + "\n```"
    let m = try XCTUnwrap(decode(reply).manifesto)
    XCTAssertEqual(m.title, "Season")
    XCTAssertEqual(m.lead, "I want this.")
    XCTAssertFalse(m.body.contains("- "))
  }

  func testEmptyBodyIsRejected() {
    XCTAssertThrowsError(try decode(#"{"title":"T","lead":"L","body":"  "}"#))
  }

  func testManifestoLeadDecodesFromOldStores() throws {
    let old = #"{"title":"T","body":"B","draftedByCoach":false}"#
    let m = try JSONDecoder().decode(Manifesto.self, from: Data(old.utf8))
    XCTAssertNil(m.lead)
    let round = try JSONDecoder().decode(Manifesto.self, from: JSONEncoder().encode(m.with(lead: "Lead.")))
    XCTAssertEqual(round.lead, "Lead.")
  }

  // MARK: Fallback

  private func assertProse(_ body: String, file: StaticString = #filePath, line: UInt = #line) {
    for bullet in ["•", "◦", "▪", "☐", "☑", "✓", "✔"] { XCTAssertFalse(body.contains(bullet), bullet, file: file, line: line) }
    for row in body.components(separatedBy: "\n") {
      let t = row.trimmingCharacters(in: .whitespaces)
      for dash in ["-", "–", "—", "*"] { XCTAssertFalse(t.hasPrefix(dash), "line starts with \(dash): \(t)", file: file, line: line) }
      XCTAssertNil(t.range(of: #"^\d+[.)]\s"#, options: .regularExpression), file: file, line: line)
    }
  }

  func testFallbackIsAboutTheSeasonAndNamesNoGoal() {
    let (d, season) = seasonData(privateTitle: "Secret Novel")
    let m = ManifestoWriter.fallback(data: d, seasonID: season.id)
    assertProse(m.body)
    XCTAssertTrue((4...6).contains(ManifestoWriter.paragraphs(m.body).count))
    XCTAssertTrue((150...260).contains(m.body.split { $0.isWhitespace }.count), "a full letter, not a slogan")
    for title in courses + ["Workout", "Secret Novel", "Admin", "spring exhibition"] { XCTAssertFalse(m.body.contains(title), title) }
    XCTAssertTrue(m.body.contains("season"))
    XCTAssertFalse((m.lead ?? "").isEmpty)
  }

  func testFallbackIsOnlyTintedByTheKindsOfGoal() {
    let mixed = ManifestoWriter.fallback(goals: [.init(title: "Open a second workshop"), .init(title: "Learn conversational Spanish")],
                                         habits: [.init(title: "Sleep by 11", cadence: "every day")])
    assertProse(mixed.body)
    for line in ["My mind is getting sharper.", "My body is getting stronger.", "The things I make are getting better."] {
      XCTAssertTrue(mixed.body.contains(line), line)
    }
    let one = ManifestoWriter.fallback(goals: [.init(title: "Take up weightlifting", why: "to prove I can")], habits: [])
    XCTAssertTrue(one.body.contains("My body is getting stronger."))
    XCTAssertFalse(one.body.contains("My mind is getting sharper."))
    XCTAssertFalse(one.body.contains("weightlifting"))
  }

  func testPromptKeepsTheGoalsInTheBackground() {
    let text = ManifestoPrompt.instructions(fullExample: false)
    XCTAssertTrue(text.contains("season as a whole"))
    XCTAssertFalse(text.contains("Name every goal"))
  }

  func testFallbackWithNothingStillWritesAParagraph() {
    let m = ManifestoWriter.fallback(goals: [], habits: [])
    XCTAssertFalse(m.body.isEmpty)
    assertProse(m.body)
  }

  func testLegacyStructuredManifestoBecomesProse() {
    let a = UUID(), b = UUID()
    var m = Manifesto(title: "Old")
    m.commitments = [ManifestoCommitment(goalId: a, why: "it opens doors", target: "a first-class mark"),
                     ManifestoCommitment(goalId: b, why: "secret")]
    m.nonNegotiables = ["Mornings are for deep work", "No phone after 11"]
    m.whenBehind = "I will cut the week to the core and book a catch-up block"
    let text = ManifestoWriter.legacyProse(m, titles: [a: "Garden Design"])
    assertProse(text)
    XCTAssertTrue(text.contains("Garden Design because it opens doors"))
    XCTAssertFalse(text.contains("secret"), "commitments for unknown or private goals are skipped")
    XCTAssertTrue(text.contains("mornings are for deep work and no phone after 11"))
    XCTAssertTrue(text.contains("When I fall behind, I’ll cut the week"))
  }

  func testOldTemplateIsShownAsTheNewFallback() {
    let (d, season) = seasonData()
    var m = Manifesto(title: "The season I do what I said I would.",
                      body: "For the next 3 weeks, until 14 December, I’m choosing a few things and giving them my best hours.\n\nI will exams. For the spring exhibition",
                      signedName: "Robin", signedAt: Date())
    m = ManifestoWriter.resolved(m, data: d, seasonID: season.id)
    XCTAssertFalse(m.body.contains("I will exams"))
    XCTAssertEqual(m.body, ManifestoWriter.fallback(data: d, seasonID: season.id).body)
    XCTAssertEqual(m.signedName, "Robin")
    XCTAssertNotNil(ManifestoWriter.cardLine(m))
  }

  func testSampleMatchesTheBrief() {
    let s = ManifestoWriter.sample
    let words = s.body.split { $0.isWhitespace }.count
    XCTAssertTrue((200...320).contains(words), "\(words) words")
    XCTAssertTrue((4...6).contains(ManifestoWriter.paragraphs(s.body).count))
    assertProse(s.body)
    XCTAssertNotNil(ManifestoWriter.cardLine(s))
  }
}
