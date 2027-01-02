import AppKit
import DoBearCore
import SwiftUI

/// The signature drawn in setup, in the ink of the page it sits on, with the empty space around it cut away.
/// Falls back to the typed name in the script face.
struct SignatureMark: View {
  let manifesto: Manifesto
  var ink: Color = Theme.ink
  /// The tallest and widest it may be drawn.
  var height: CGFloat = 40
  var width: CGFloat = 220
  var typedSize: CGFloat = 30

  var body: some View {
    if let drawn = manifesto.signatureImage.flatMap(DrawnSignature.init) {
      let scale = min(1, height / drawn.size.height, width / drawn.size.width)
      Image(nsImage: drawn.image).resizable().renderingMode(.template).foregroundStyle(ink)
        .frame(width: drawn.size.width * scale, height: drawn.size.height * scale)
        .accessibilityLabel("Your signature")
    } else if let name = manifesto.signedName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      // Script letters reach past their own line: the side padding keeps their loops whole.
      Text(name).font(signatureFont(size: typedSize)).lineLimit(1).minimumScaleFactor(0.45).foregroundStyle(ink)
        .padding(.horizontal, 6).padding(.leading, -6)
    }
  }
}

/// A saved signature cut to its ink. `size` is its size in the box it was drawn in.
struct DrawnSignature {
  /// The signing box in setup. Saved pictures always cover all of it, whatever shape the file is.
  static let box = CGSize(width: 340, height: 64)
  let image: NSImage
  let size: CGSize

  private final class Entry { let value: DrawnSignature?; init(_ value: DrawnSignature?) { self.value = value } }
  private static let cache = NSCache<NSData, Entry>()

  init?(_ data: Data) {
    if let known = Self.cache.object(forKey: data as NSData) {
      guard let value = known.value else { return nil }
      self = value
      return
    }
    let made = Self.make(data)
    Self.cache.setObject(Entry(made), forKey: data as NSData)
    guard let made else { return nil }
    self = made
  }

  private init(image: NSImage, size: CGSize) { self.image = image; self.size = size }

  private static func make(_ data: Data) -> DrawnSignature? {
    guard let source = NSBitmapImageRep(data: data)?.cgImage else { return nil }
    let w = source.width, h = source.height
    var alpha = [UInt8](repeating: 0, count: w * h)
    let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
      guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
      context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }
    var minX = w, maxX = -1, minY = h, maxY = -1
    for y in 0..<h {
      for x in 0..<w where alpha[y * w + x] > 12 {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    guard maxX >= minX, maxY >= minY else { return nil }
    let ink = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    guard let cut = source.cropping(to: ink) else { return nil }
    let size = CGSize(width: ink.width / CGFloat(w) * box.width, height: ink.height / CGFloat(h) * box.height)
    return DrawnSignature(image: NSImage(cgImage: cut, size: size), size: size)
  }
}
