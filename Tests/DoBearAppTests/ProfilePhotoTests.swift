import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import DoBear
@testable import DoBearCore

@MainActor final class ProfilePhotoTests: XCTestCase {
  private func picture(_ w: Int, _ h: Int, rotated: Bool = false) throws -> URL {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
    let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    let place = [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 0.1, kCGImagePropertyGPSLongitudeRef: "W"] as CFDictionary
    CGImageDestinationAddImage(out, c.makeImage()!, [kCGImagePropertyGPSDictionary: place, kCGImagePropertyOrientation: rotated ? 6 : 1] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(out))
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  func testAnyShapeBecomesASmallSquareWithoutItsPlace() throws {
    for (w, h, turned) in [(3000, 800, false), (600, 2400, false), (40, 40, false), (1200, 900, true)] {
      let url = try picture(w, h, rotated: turned)
      let before = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil) as! [CFString: Any]
      XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the test picture has a place")
      let data = try XCTUnwrap(ProfilePhoto.make(from: url))
      XCTAssertLessThan(data.count, 150_000)
      let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as! [CFString: Any]
      XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, ProfilePhoto.side)
      XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, ProfilePhoto.side)
      XCTAssertNil(props[kCGImagePropertyGPSDictionary])
      // The picture fills the square to its corners.
      let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
      for p in [0, ProfilePhoto.side - 1] {
        XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: p, y: p)?.usingColorSpace(.sRGB)).redComponent, 0.4)
      }
    }
  }

  func testAFileThatIsNotAPictureIsRefused() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    try Data("not a picture".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    XCTAssertNil(ProfilePhoto.make(from: url))
  }

  func testSavedWithThePlannerAndOlderPlannersStillOpen() throws {
    var settings = AppSettings()
    let old = try JSONEncoder().encode(settings)
    XCTAssertNil(try JSONDecoder().decode(AppSettings.self, from: old).profilePhoto)
    settings.profilePhoto = Data([1, 2, 3])
    XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)).profilePhoto, Data([1, 2, 3]))
  }

  func testSeasonLine() {
    let cal = AppCalendar.current, start = cal.date(from: DateComponents(year: 2026, month: 12, day: 28))!
    func day(_ n: Int) -> Date { cal.date(byAdding: .hour, value: 15, to: cal.date(byAdding: .day, value: n, to: start)!)! }
    let season = Season(title: "Spring", start: start, end: cal.date(byAdding: .day, value: 84, to: start)!)
    for (n, words) in [(-3, "Starts in 3 days"), (-1, "Starts tomorrow"), (0, "Day 1 of 84"), (83, "Day 84 of 84"), (84, "Ended")] {
      XCTAssertEqual(ProfileHeader.progress(season, now: day(n), calendar: cal), words)
    }
  }
}
