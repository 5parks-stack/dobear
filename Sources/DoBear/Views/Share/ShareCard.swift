import DoBearCore
import DoBearPlanner
import SwiftUI

/// Pictures people can post: the Focus Clock and the Season Climb. One switch for the whole feature.
enum ShareCards {
  static let isOn = true
}

enum ShareFormat: String, CaseIterable, Identifiable {
  case story = "Story", square = "Square", sticker = "Transparent"
  var id: Self { self }
  /// Pixels, and the units the art is drawn in.
  var size: CGSize { self == .story ? CGSize(width: 1080, height: 1920) : CGSize(width: 1080, height: 1080) }
  var hasBackground: Bool { self != .sticker }
}

enum ShareCard: Equatable {
  case clock(BearClock)
  case climb(SeasonClimb)

  var panelTitle: String {
    switch self {
    case .clock: "Share your focus clock"
    case .climb: "Share your climb"
    }
  }

  /// One line under the picture: what it shows, and what it gives away.
  var note: String {
    switch self {
    case .clock(let clock):
      if case .typed = clock.stage {
        return "Your type is the four-hour stretch holding the most of your focus time. The picture shows roughly when you work."
      }
      return "Your type appears after \(BearClock.typeDays) focus days. The picture shows roughly when you work."
    case .climb: return "Height is the share of your planned milestones finished by that date. Private goals are left out."
    }
  }

  /// The words people post with it. Editable in the panel.
  var postLine: String {
    switch self {
    case .clock(let clock):
      if case .typed(let kind, _) = clock.stage { return "Apparently I’m a \(kind.bear). What are you?" }
      return "My first-week focus clock. Which bear will I be?"
    case .climb(let climb):
      let weeks = Self.count(climb.weeks, "week"), flags = Self.count(climb.flags.count, "flag")
      if climb.isBaseCamp { return climb.isFinished ? "Back at base camp, planning the next climb." : "At base camp. The climb starts here." }
      if climb.isFinished { return "\(weeks), \(flags). This was my climb." }
      return climb.isAtTop ? "\(weeks), \(flags). I’m at the top." : "\(weeks) in, \(flags) up. Still climbing."
    }
  }

  var fileName: String {
    switch self {
    case .clock: "DoBear focus clock"
    case .climb: "DoBear climb"
    }
  }

  /// VoiceOver's description of the picture.
  var spoken: String {
    switch self {
    case .clock(let clock):
      if case .typed(let kind, let start) = clock.stage {
        return "\(kind.bear). A bear’s face in a round 24-hour clock. Most focus is \(Self.hours(from: start))."
      }
      return "My first-week clock. A bear’s face in a round 24-hour clock."
    case .climb(let climb):
      let flags = Self.count(climb.flags.count, "flag")
      if climb.isBaseCamp { return "Base camp. A bear and a tent at the foot of a mountain." }
      return climb.isFinished || climb.isAtTop ? "A bear at its highest camp at sunrise, with \(flags) on the trail."
        : "A bear part of the way up a mountain, with \(flags) on the trail."
    }
  }

  /// "9 PM to 1 AM" or "21:00 to 01:00".
  static func hours(from start: Int) -> String {
    TimeFormat.hourLabel(start) + " to " + TimeFormat.hourLabel(start + BearClock.stretchHours)
  }

  static func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
}

extension BearClock.Kind {
  var bear: String { rawValue.capitalized + " Bear" }
}
