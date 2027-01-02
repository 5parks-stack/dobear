import XCTest
@testable import DoBearAI
@testable import DoBearCore
@testable import DoBearPlanner

/// Everything that reads the owner's own words, given awkward ones: nothing crashes, and a long paste doesn't stall typing.
@MainActor final class AwkwardTextTests: XCTestCase {
  func testNothingCrashesOrStalls() {
    let nines = String(repeating: "9", count: 40)
    let texts = [
      "", " ", "\n", "\u{0}", "\u{FEFF}", "%@ %s %n", "\\", "\"", "“”", "[", "(", "*", "**", "****", "- [", "- [ ]", "[](", "`", "#", "!", ":", "..", "@",
      nines, nines + " min", nines + "h", nines + ":" + nines, nines + "%", nines + "/" + nines, "at " + nines + " pm", "next " + nines + " days", nines + "-12-31", "2026-99-99", "2026-02-30..2026-01-01",
      "\(nines). item", "👩‍👩‍👧‍👦🏳️‍🌈é́́́́ 5 min", "مكالمة مع أحمد الساعة ٣ مساءً لمدة ٣٠ دقيقة", "会議は午後3時から30分", "שלום 5 min", "ไทย ๓๐ นาที", "İIıi 1h", "ß ﬁ ½h", "\u{202E}evil 1h30",
      "{\"a\":", "{\"message\": \"x\"}", "```json\n{}\n```", "}{", "<think>", "<think>x</think>y",
    ]
    let long = [
      String(repeating: "a", count: 2000), String(repeating: "9 ", count: 1000), String(repeating: "word ", count: 400), String(repeating: " ", count: 2000),
      String(repeating: "- [ ] task 5 min\n", count: 120), String(repeating: "**a* ", count: 400), String(repeating: "[(", count: 1000), String(repeating: "{\"", count: 1000),
      String(repeating: "at 3 pm and ", count: 170), String(repeating: "\n", count: 2000), String(repeating: "“a. ", count: 500), String(repeating: "1h ", count: 600),
    ]
    let now = Date(timeIntervalSince1970: 1_800_000_000), cal = AppCalendar.current
    let readers: [(String, (String) -> Void)] = [
      ("CoachAsk.parts", { _ = CoachAsk.parts($0) }),
      ("CoachAsk.needsAnswer", { _ = CoachAsk.needsAnswer($0) }),
      ("CoachAsk.pieces", { _ = CoachAsk.pieces($0) }),
      ("EditValidator.localTime", { _ = EditValidator.localTime($0) }),
      ("OwnerWords.clockMinutes", { _ = OwnerWords.clockMinutes(in: $0) }),
      ("OwnerWords.lengths", { _ = OwnerWords.lengths(in: $0) }),
      ("OwnerWords.agrees", { _ = OwnerWords.agrees($0) }),
      ("OwnerWords.reverts", { _ = OwnerWords.reverts($0) }),
      ("OwnerWords.wantsOffHours", { _ = OwnerWords.wantsOffHours($0) }),
      ("OwnerWords.mayHoldRule", { _ = OwnerWords.mayHoldRule($0) }),
      ("OwnerWords.limitsTimes", { _ = OwnerWords.limitsTimes($0) }),
      ("OwnerWords.namesNumber", { _ = OwnerWords.namesNumber($0) }),
      ("OwnerWords.ruleMinutes", { _ = OwnerWords.ruleMinutes(in: $0) }),
      ("OwnerWords.makesException", { _ = OwnerWords.makesException($0) }),
      ("OwnerWords.wholeList", { _ = OwnerWords.wholeList($0) }),
      ("OwnerWords.asksToRemove", { _ = OwnerWords.asksToRemove($0) }),
      ("OwnerWords.offersToRemove", { _ = OwnerWords.offersToRemove($0) }),
      ("OwnerWords.forbidsDeletion", { _ = OwnerWords.forbidsDeletion($0) }),
      ("OwnerWords.asksToDelete", { _ = OwnerWords.asksToDelete($0) }),
      ("OwnerWords.lightens", { _ = OwnerWords.lightens($0) }),
      ("OwnerWords.namedStems", { _ = OwnerWords.namedStems($0) }),
      ("OwnerWords.roughWeek", { _ = OwnerWords.roughWeek($0) }),
      ("OwnerWords.tooMuch", { _ = OwnerWords.tooMuch($0) }),
      ("OwnerWords.isBehind", { _ = OwnerWords.isBehind($0) }),
      ("OwnerWords.daysAhead", { _ = OwnerWords.daysAhead($0) }),
      ("OwnerWords.meansAll", { _ = OwnerWords.meansAll($0) }),
      ("OwnerWords.unpins", { _ = OwnerWords.unpins($0) }),
      ("OwnerWords.asksToPin", { _ = OwnerWords.asksToPin($0) }),
      ("OwnerWords.forbidsChanges", { _ = OwnerWords.forbidsChanges($0) }),
      ("OwnerWords.stems", { _ = OwnerWords.stems($0) }),
      ("ItemName.plain", { _ = ItemName.plain($0) }),
      ("CoachProposalText.minutes", { _ = CoachProposalText.minutes(in: $0) }),
      ("ChatIntent.asksForWeb", { _ = ChatIntent.asksForWeb($0) }),
      ("ChatIntent.isDayPlanRequest", { _ = ChatIntent.isDayPlanRequest($0) }),
      ("ChatIntent.isWeekPlanRequest", { _ = ChatIntent.isWeekPlanRequest($0) }),
      ("ChatIntent.isSmallTalk", { _ = ChatIntent.isSmallTalk($0) }),
      ("ChatIntent.isHowTo", { _ = ChatIntent.isHowTo($0) }),
      ("ChatIntent.describesChange", { _ = ChatIntent.describesChange($0) }),
      ("ChatIntent.singleTarget", { _ = ChatIntent.singleTarget($0) }),
      ("ContextGateway.clean", { _ = ContextGateway.clean($0) }),
      ("ManifestoWriter.isLegacyTemplate", { _ = ManifestoWriter.isLegacyTemplate($0) }),
      ("ManifestoWriter.paragraphs", { _ = ManifestoWriter.paragraphs($0) }),
      ("ManifestoWriter.firstSentence", { _ = ManifestoWriter.firstSentence($0) }),
      ("ManifestoWriter.lowerFirst", { _ = ManifestoWriter.lowerFirst($0) }),
      ("NudgeEvidence.stop", { _ = NudgeEvidence.stop($0) }),
      ("NudgeEvidence.short", { _ = NudgeEvidence.short($0) }),
      ("ProviderFailure.name", { _ = ProviderFailure.name($0) }),
      ("LMStudioProvider.stripThinking", { _ = LMStudioProvider.stripThinking($0) }),
      ("CoachAnswerQuality.isIncomplete", { _ = CoachAnswerQuality.isIncomplete($0) }),
      ("SkillValidator.extractJSON", { _ = SkillValidator.extractJSON($0) }),
      ("SkillValidator.claimsProposal", { _ = SkillValidator.claimsProposal($0) }),
      ("SkillValidator.clockTimes", { _ = SkillValidator.clockTimes($0) }),
      ("SkillValidator.partOfDay", { _ = SkillValidator.partOfDay($0) }),
      ("TaskText.minutes", { _ = TaskText.minutes(in: $0) }),
      ("TaskText.mustComeFirst", { _ = TaskText.mustComeFirst($0) }),
      ("TaskTitleTidy.wordCount", { _ = TaskTitleTidy.wordCount($0) }),
      ("OwnerWords.weekendDays", { _ = OwnerWords.weekendDays(in: $0) }),
      ("OwnerWords.partOfDay", { _ = OwnerWords.partOfDay(in: $0) }),
      ("OwnerWords.dailyHours", { _ = OwnerWords.dailyHours(in: $0) }),
      ("OwnerWords.asksForOneTask", { _ = OwnerWords.asksForOneTask($0) }),
      ("AppNames.fallback", { _ = AppNames.fallback($0) }),
      ("NotesMerge.normalized", { _ = NotesMerge.normalized($0) }),
      ("BlockLength.explicitMinutes", { _ = BlockLength.explicitMinutes(in: $0) }),
      ("MarkdownSpans.parse", { _ = MarkdownSpans.parse($0) }),
      ("OpenAtStartPlan.dedupeKey", { _ = OpenAtStartPlan.dedupeKey($0) }),
      ("SettingsSearch.matches", { _ = SettingsSearch.matches($0) }),
      ("StoreLoader.stampOf", { _ = StoreLoader.stampOf($0) }),
      ("TaskRules.tags", { _ = TaskRules.tags(in: $0) }),
      ("TaskRules.namesAnEvent", { _ = TaskRules.namesAnEvent($0) }),
      ("TimeFormat.unbroken", { _ = TimeFormat.unbroken($0) }),
      ("FirstWeekPlanner.isWorkout", { _ = FirstWeekPlanner.isWorkout($0) }),
      ("GoalSums.unit", { _ = GoalSums.unit($0) }),
      ("HabitStats.normalize", { _ = HabitStats.normalize($0) }),
      ("ChartCSV.field", { _ = ChartCSV.field($0) }),
      ("TaskDragPayload.parse", { _ = TaskDragPayload.parse($0) }),
      ("SearchQuery.minutes", { _ = SearchQuery.minutes($0) }),
      ("SearchIndex.hashtags", { _ = SearchIndex.hashtags($0) }),
      ("SearchIndex.fold", { _ = SearchIndex.fold($0) }),
      ("SearchIndex.slug", { _ = SearchIndex.slug($0) }),
      ("TitleKey.make", { _ = TitleKey.make($0) }),
      ("StarterPlans.isWorkout", { _ = StarterPlans.isWorkout($0) }),
      ("StarterPlans.isTraining", { _ = StarterPlans.isTraining($0) }),
      ("StarterPlans.hasNoSyllabus", { _ = StarterPlans.hasNoSyllabus($0) }),
      ("QuickCapture", { _ = QuickCaptureParser.parse($0, now: now) }),
      ("Search.parse", { _ = SearchQuery.parse($0, now: now) }),
      ("CoachIntent.day", { _ = OwnerWords.day(in: $0, now: now, calendar: cal) }),
      ("Notes html", { _ = NotesText.markdown(fromHTML: NotesText.html(fromMarkdown: $0)) }),
      ("newline", { _ = MarkdownEdits.newline(in: $0, selection: NSRange(location: ($0 as NSString).length, length: 0)) }),
    ]
    var slow: [String] = []
    for (name, read) in readers {
      for t in texts { read(t) }
      for (i, t) in long.enumerated() {
        let start = ContinuousClock.now
        read(t)
        let took = start.duration(to: .now)
        if took > .seconds(2) { slow.append("\(name) #\(i) \(took)") }
      }
    }
    XCTAssertEqual(slow, [])
  }

  func testNoteEditsWithAnySelection() {
    var state: UInt64 = 7
    func random(_ n: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((state >> 33) % UInt64(max(1, n))) }
    let pieces = ["**bold**", "*", "- [ ] ", "- [x] done", "3. ", "\n", "👩‍👩‍👧‍👦", "é", "# ", "/", "[a](b)", "`c`", "שלום", " ", "~~", "text"]
    for _ in 0..<20_000 {
      let text = (0..<random(8)).map { _ in pieces[random(pieces.count)] }.joined(), length = (text as NSString).length
      let at = random(length + 1), selection = NSRange(location: at, length: random(length - at + 1))
      _ = MarkdownSpans.parse(text)
      _ = MarkdownEdits.toggle(["**", "*", "`", "~~"][random(4)], in: text, selection: selection)
      _ = MarkdownEdits.link(in: text, selection: selection)
      _ = MarkdownEdits.newline(in: text, selection: selection)
      _ = MarkdownEdits.toggleCheck(in: text, at: at, selection: selection)
      _ = MarkdownEdits.slash(in: text, caret: at)
    }
  }
}
