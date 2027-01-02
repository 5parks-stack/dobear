import Foundation

/// The part of a Coach reply that needs something from the owner: a question, or "say …". It is shown in bold, on its own
/// line when it ends the reply, so nobody misses it at the end of a long paragraph.
public enum CoachAsk {
  public struct Part: Equatable, Sendable {
    public var text: String
    public var asks: Bool
  }

  public static func parts(_ reply: String) -> [Part] {
    let text = reply.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    var out = [Part]()
    func add(_ s: String, _ asks: Bool) {
      if let last = out.last, last.asks == asks { out[out.count - 1].text += s } else { out.append(Part(text: s, asks: asks)) }
    }
    for piece in pieces(text) { add(piece, needsAnswer(piece)) }
    // The closing question gets a line of its own.
    if out.count > 1, let last = out.last, last.asks, !out[out.count - 2].text.hasSuffix("\n") {
      let before = out[out.count - 2].text.trimmingCharacters(in: .whitespaces)
      out[out.count - 2].text = (before.hasSuffix(";") ? String(before.dropLast()) + "." : before) + "\n\n"
      out[out.count - 1].text = last.text.prefix(1).uppercased() + last.text.dropFirst()
    }
    return out
  }

  static func needsAnswer(_ piece: String) -> Bool {
    let t = piece.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"”’')")))
    return t.hasSuffix("?") || t.range(of: #"\b(say|reply|type|tell me)\b[^.;]{0,12}["“]"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// Sentences, also cut at a semicolon and at a new line, each with the space after it. Nothing is lost.
  static func pieces(_ text: String) -> [String] {
    var out = [String](), rest = text[...]
    while let r = rest.range(of: #"[.!?]+["”’')]*\s+|;\s+|\n+"#, options: .regularExpression) {
      out.append(String(rest[..<r.upperBound])); rest = rest[r.upperBound...]
    }
    if !rest.isEmpty { out.append(String(rest)) }
    return out
  }
}
