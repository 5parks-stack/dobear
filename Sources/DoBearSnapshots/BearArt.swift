import AppKit
import DoBearAI
import SwiftUI

/// `--bear-art <dir>`: every mood of the bear as artwork for the website and print, drawn by the app's own `BearMark`.
/// Blue without a tile is the Coach; on the navy tile it is the DoBear mascot (the alert one is the app icon).
@MainActor enum BearArt {
  struct Pose {
    let name: String
    let use: String
    var mood: CoachMood = .warm
    var happy = false
    var headphones = false
  }
  static let poses = [
    Pose(name: "alert", use: "New proposals and late starts. On the tile: the app icon and sidebar logo", mood: .alert),
    Pose(name: "warm", use: "Reviews and quiet, friendly moments", mood: .warm),
    Pose(name: "focused", use: "Focus sessions and put-off work", mood: .focused),
    Pose(name: "happy", use: "Finished work", mood: .alert, happy: true),
    Pose(name: "thinking", use: "Headphones on while an AI request runs", mood: .alert, headphones: true),
  ]
  static let pixels = [1024, 512, 256]

  static func bear(_ pose: Pose, tile: Bool, size: CGFloat) -> some View {
    BearMark(mood: pose.mood, size: size, headphones: pose.headphones, tile: tile, happy: pose.happy)
      .environment(\.colorScheme, .light)
  }

  static func write(to dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var rows: [String] = []
    for tile in [false, true] {
      for pose in poses {
        let base = (tile ? "dobear-tile-" : "coach-") + pose.name
        for px in pixels {
          let renderer = ImageRenderer(content: bear(pose, tile: tile, size: CGFloat(px)))
          renderer.scale = 1
          renderer.isOpaque = false
          guard let image = renderer.cgImage,
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
          else { throw CocoaError(.fileWriteUnknown) }
          try png.write(to: dir.appendingPathComponent("\(base)-\(px).png"))
        }
        try pdf(bear(pose, tile: tile, size: 1024), to: dir.appendingPathComponent(base + ".pdf"))
        rows.append("| `\(base)` | \(tile ? "DoBear" : "Coach") | \(pose.use) |")
      }
    }
    try readme(rows).write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    print("bear art: \(rows.count) bears, \(rows.count * pixels.count) PNGs, \(rows.count) PDFs")
  }

  /// Draws into a PDF context, so the shapes stay paths.
  private static func pdf<V: View>(_ view: V, to url: URL) throws {
    var written = false
    ImageRenderer(content: view).render { size, draw in
      var box = CGRect(origin: .zero, size: size)
      guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
      context.beginPDFPage(nil)
      draw(context)
      context.endPDFPage()
      context.closePDF()
      written = true
    }
    if !written { throw CocoaError(.fileWriteUnknown) }
  }

  private static func readme(_ rows: [String]) -> String {
    """
    # Bear artwork

    Exported from the app’s own drawing code (`BearMark.swift`). To update it, run this in the DoBear project:

        swift run DoBearSnapshots --bear-art <this folder>

    **Blue bear with no tile = Coach.** Use it only beside Coach content.
    **Bear on the navy tile = DoBear**, the mascot. Use it for the logo, branding and everything else.

    Each bear comes as `<name>-1024.png`, `<name>-512.png`, `<name>-256.png` and `<name>.pdf`.

    | Name | Means | Use |
    |---|---|---|
    \(rows.joined(separator: "\n"))

    - PNGs have a transparent background. The tiled ones are transparent outside the rounded corners.
    - PDFs are vector, so they scale to any size.
    - Colours are the light-appearance ones: body #4A7BFF, ears and muzzle #8FB0FF, ink #141826, tile #0F1B3D.
    - The headphones are dark. On a dark page they disappear, so use the thinking bear on light backgrounds.
    - Don’t recolour the bears, and don’t put the Coach bear on a navy tile of your own.

    """
  }
}
