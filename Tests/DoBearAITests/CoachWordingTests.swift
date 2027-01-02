import DoBearCore
import XCTest
@testable import DoBearAI

/// Ten common constructions with four different endings in each direction.
/// Deliberately written like short messages, including dropped apostrophes.
final class CoachWordingTests: XCTestCase {
  private let cal = AppCalendar.current
  private var friday: Date { cal.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 19))! }

  private func preview(rest: Bool = false) -> GatewayPreview {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .claudeCode)
    if rest { d.settings.planner.restDays = [cal.startOfDay(for: friday)] }
    var input = CoachInput(data: d)
    input.now = cal.date(byAdding: .day, value: -4, to: friday)!
    return ContextGateway.preview(skill: .coachChat, input: input)
  }

  func testDeleteOrKeep() {
    for verb in ["delete", "remove", "erase", "trash"] {
      for phrase in ["i don't want these anymore # them", "i don't need it # it", "dont need those now # them",
                     "i do not want it anymore # it", "i dont want these # them", "no longer need this # it",
                     "i dont need that task # it", "can u # the file", "its done pls # it", "ive finished # them"] {
        let words = phrase.replacingOccurrences(of: "#", with: verb)
        XCTAssertFalse(OwnerWords.forbidsDeletion(words), words)
        XCTAssertTrue(OwnerWords.asksToDelete(words), words)
      }
      let past = verb + (verb.hasSuffix("e") ? "d" : "ed")
      let ing = (verb.hasSuffix("e") ? String(verb.dropLast()) : verb) + "ing"
      for words in ["don't want to \(verb)", "don't need to \(verb)", "don't want you \(ing)",
                    "dont \(verb) them", "never ever \(verb) these", "do not \(verb) that", "without \(ing) it",
                    "i don’t want this \(past)", "no \(ing) pls", "yes but dont actually \(verb) anything"] {
        XCTAssertTrue(OwnerWords.forbidsDeletion(words), words)
        XCTAssertFalse(OwnerWords.asksToDelete(words), words)
      }
    }
  }

  func testClockBelongsToTheTask() {
    var p = preview()
    for title in ["gym", "call mum", "study", "write essay"] {
      for phrase in ["i have to # at 7pm book it", "ive got to # at 7pm", "# after work at 7pm",
                     "don't forget # at 7pm", "dont forget to # at 7pm", "book # for 7pm",
                     "i need to # at 7 pm", "can u put # at 19:00", "have to # at 7pm pls", "fit # in at 7pm"] {
        p.words = phrase.replacingOccurrences(of: "#", with: title)
        p.namedMinutes = OwnerWords.clockMinutes(in: p.words)
        XCTAssertTrue(p.askedForTime(friday, title: title), p.words)
      }
      for phrase in ["i have a class at 7pm book #", "# due by 7pm", "busy until 7pm fit # in",
                     "ive got a call at 7pm schedule #", "dont book # at 7pm", "# after 7pm", "# before 7pm",
                     "# between 7pm and 9pm", "# deadline 7pm", "avoid 7pm for #"] {
        p.words = phrase.replacingOccurrences(of: "#", with: title)
        p.namedMinutes = OwnerWords.clockMinutes(in: p.words)
        XCTAssertFalse(p.askedForTime(friday, title: title), p.words)
      }
    }
    p.words = "I've got to study at 9pm"; p.namedMinutes = OwnerWords.clockMinutes(in: p.words)
    XCTAssertTrue(p.askedForTime(friday.addingTimeInterval(7200), title: "study"))
  }

  func testClearingADayDoesNotNameItsPinnedWork() {
    let pinned = Block(title: "Friday gym", start: friday, end: friday.addingTimeInterval(1800), isPinned: true)
    var p = preview()
    for day in ["friday", "fri", "this friday", "next friday"] {
      for words in ["clear \(day)", "can u clear \(day)", "clear out \(day)", "free up \(day)",
                    "clear \(day) but keep gym", "empty \(day)", "pls clear \(day) except gym",
                    "clear \(day) dont touch gym", "clear \(day) apart from gym", "clear \(day) but not gym"] {
        p.mayRemove = OwnerWords.asksToRemove(words)
        p.lightensOnly = OwnerWords.lightens(words)
        p.named = OwnerWords.namedStems(words)
        XCTAssertFalse(p.mayUnschedule(pinned), words)
      }
      for words in ["cancel gym \(day)", "clear \(day) including gym", "take gym off \(day)", "unschedule gym \(day)",
                    "cancel my gym on \(day)", "unbook gym \(day)", "take the gym off on \(day)", "skip gym \(day)",
                    "cancel \(day) gym", "clear \(day) and cancel gym too"] {
        p.mayRemove = OwnerWords.asksToRemove(words)
        p.lightensOnly = OwnerWords.lightens(words)
        p.named = OwnerWords.namedStems(words)
        XCTAssertTrue(p.mayUnschedule(pinned), words)
      }
    }
  }

  func testRestDayRequiresThisTaskOnThatDay() {
    var p = preview(rest: true)
    for title in ["gym", "call mum", "study", "write essay"] {
      for phrase in ["book # friday at 7pm", "move # to fri at 7pm", "schedule # on friday at 7pm",
                     "# friday at 7pm", "put # at 7pm friday", "i have to # friday at 7pm", "ive got to # on friday at 7pm",
                     "dont forget # friday at 7pm", "do # on fri at 7pm", "book # on the 15th at 7pm"] {
        p.words = phrase.replacingOccurrences(of: "#", with: title)
        p.namedMinutes = OwnerWords.clockMinutes(in: p.words)
        XCTAssertTrue(p.askedOnDay(friday, title: title), p.words)
      }
      for phrase in ["book # at 7pm", "book # thursday at 7pm", "# friday deadline 7pm",
                     "i have class friday at 7pm book #", "busy friday at 7pm schedule #", "avoid friday book # at 7pm",
                     "dont book # friday at 7pm", "# by friday at 7pm", "book # at 7pm but keep friday free",
                     "book # thursday at 7pm and book piano friday"] {
        p.words = phrase.replacingOccurrences(of: "#", with: title)
        p.namedMinutes = OwnerWords.clockMinutes(in: p.words)
        XCTAssertFalse(p.askedOnDay(friday, title: title), p.words)
      }
    }
  }
}
