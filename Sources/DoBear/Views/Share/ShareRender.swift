import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The picture at any size. It is always drawn in the light palette, on a 1080-unit wide canvas.
struct ShareCardView: View {
  let card: ShareCard
  let format: ShareFormat
  var showNames = false

  var body: some View {
    Canvas { c, size in
      c.scaleBy(x: size.width / format.size.width, y: size.height / format.size.height)
      switch card {
      case .clock(let clock): FocusClockArt(clock: clock, format: format).draw(&c)
      case .climb(let climb): SeasonClimbArt(climb: climb, format: format, showNames: showNames).draw(&c)
      }
    }
    .aspectRatio(format.size, contentMode: .fit)
    // Hills and sunrays run past the edges.
    .clipped()
    .environment(\.colorScheme, .light)
    .accessibilityElement()
    .accessibilityLabel(card.spoken)
    .accessibilityAddTraits(.isImage)
  }
}

@MainActor enum ShareRender {
  static func image(_ card: ShareCard, _ format: ShareFormat, showNames: Bool = false) -> CGImage? {
    let size = format.size
    let renderer = ImageRenderer(content: ShareCardView(card: card, format: format, showNames: showNames)
      .frame(width: size.width, height: size.height))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: (format.hasBackground ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)
    else { return nil }
    // Drawn straight into our own bitmap. The renderer's `cgImage` can differ by a shade from one run to the next.
    renderer.render { _, draw in draw(context) }
    return context.makeImage()
  }

  static func png(_ card: ShareCard, _ format: ShareFormat, showNames: Bool = false) -> Data? {
    guard let image = image(card, format, showNames: showNames) else { return nil }
    let data = NSMutableData()
    guard let out = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(out, image, nil)
    guard CGImageDestinationFinalize(out) else { return nil }
    return stripped(data as Data)
  }

  /// Keeps only what a viewer needs to draw the picture: no dates, device, software or text chunks.
  static func stripped(_ png: Data) -> Data? {
    let bytes = [UInt8](png), keep: Set<String> = ["IHDR", "PLTE", "tRNS", "sRGB", "gAMA", "cHRM", "IDAT", "IEND"]
    guard bytes.count > 8 else { return nil }
    var out = Data(bytes[0..<8]), at = 8
    while at + 12 <= bytes.count {
      let length = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }, end = at + 12 + length
      guard end <= bytes.count, let name = String(bytes: bytes[at + 4..<at + 8], encoding: .ascii) else { return nil }
      if keep.contains(name) { out.append(contentsOf: bytes[at..<end]) }
      at = end
    }
    return out
  }
}
