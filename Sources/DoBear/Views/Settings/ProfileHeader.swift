import AppKit
import DoBearCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Settings › General, top centre: the owner's picture with their name and season beside it.
struct ProfileHeader: View {
  @EnvironmentObject private var store: DataStore
  @EnvironmentObject private var env: AppEnvironment
  @State private var hovering = false
  @State private var targeted = false
  @State private var overName = false
  @FocusState private var naming: Bool
  @State private var problem: String?

  private static let size: CGFloat = 92

  private var photo: NSImage? { store.settings.profilePhoto.flatMap(NSImage.init(data:)) }
  private var name: String { store.settings.userName.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 20) {
        picture
        VStack(alignment: .leading, spacing: 4) {
          TextField("Add your name", text: store.binding(\.userName))
            .textFieldStyle(.plain).font(Theme.Font.page).foregroundStyle(Theme.ink)
            .focused($naming).onSubmit { naming = false }
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Theme.surface2.opacity(naming || overName ? 1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.horizontal, -6).onHover { overName = $0 }
            .settingAnchor("Name")
          if let season = env.displayedSeason {
            Text(season.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink2).lineLimit(1)
            Text(TimeFormat.dateRange(season.start, season.lastDay, now: AppClock.now, calendar: env.calendar))
              .font(Theme.Font.ui).foregroundStyle(Theme.muted)
            Text(Self.progress(season, now: AppClock.now, calendar: env.calendar)).font(Theme.Font.ui).foregroundStyle(Theme.muted)
          } else {
            Text("No season yet").font(Theme.Font.ui).foregroundStyle(Theme.muted)
          }
          HStack(spacing: 14) {
            LinkButton(title: photo == nil ? "Add photo" : "Change photo") { choose() }
            if photo != nil { LinkButton(title: "Remove") { store.updateSettings { $0.profilePhoto = nil } } }
          }
          .padding(.top, 2)
        }
        .frame(width: 240, alignment: .leading)
      }
      if let problem { Text(problem).font(Theme.Font.caption).foregroundStyle(Theme.badText) }
    }
    .frame(maxWidth: .infinity)
    .settingAnchor("Profile picture")
  }

  private var picture: some View {
    Button { choose() } label: {
      ZStack {
        Circle().fill(Theme.surface2)
        if let photo {
          Image(nsImage: photo).resizable().interpolation(.high).scaledToFill()
        } else if let first = name.first {
          Text(String(first).uppercased()).font(.system(size: 38, weight: .semibold, design: .rounded)).foregroundStyle(Theme.ink2)
        } else {
          Image(systemName: "person.fill").font(.system(size: 34)).foregroundStyle(Theme.muted)
        }
        if hovering || targeted {
          Circle().fill(.black.opacity(0.4))
          Image(systemName: "camera.fill").font(.system(size: 20)).foregroundStyle(.white)
        }
      }
      .frame(width: Self.size, height: Self.size)
      .clipShape(Circle())
      .overlay(Circle().strokeBorder(targeted ? Theme.accent : Theme.line, lineWidth: targeted ? 2 : 1))
      .contentShape(Circle())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }
    .help(photo == nil ? "Add a profile picture" : "Change your profile picture")
    .accessibilityLabel(photo == nil ? "Add a profile picture" : "Change your profile picture")
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first(where: \.isFileURL) else { return false }
      return use(url)
    } isTargeted: { targeted = $0 }
  }

  /// "Starts in 3 days", "Day 5 of 84" or "Ended".
  static func progress(_ season: Season, now: Date, calendar: Calendar) -> String {
    let today = calendar.startOfDay(for: now), first = calendar.startOfDay(for: season.start), last = calendar.startOfDay(for: season.lastDay)
    func days(_ a: Date, _ b: Date) -> Int { calendar.dateComponents([.day], from: a, to: b).day ?? 0 }
    if today < first {
      let wait = days(today, first)
      return wait == 1 ? "Starts tomorrow" : "Starts in \(wait) days"
    }
    if today > last { return "Ended" }
    return "Day \(days(first, today) + 1) of \(days(first, last) + 1)"
  }

  private func choose() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.prompt = "Choose"
    panel.present { use($0) }
  }

  @discardableResult private func use(_ url: URL) -> Bool {
    guard let data = ProfilePhoto.make(from: url) else {
      problem = "Couldn’t open that picture. Try a JPEG or PNG."
      return false
    }
    problem = nil
    store.updateSettings { $0.profilePhoto = data }
    return true
  }
}

/// A small square copy of the chosen picture. It is drawn afresh, so nothing else in the file (place, camera, date) is kept.
enum ProfilePhoto {
  static let side = 368

  static func make(from url: URL) -> Data? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1600,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), image.width > 0, image.height > 0,
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    let box = CGFloat(side), scale = box / CGFloat(min(image.width, image.height))
    let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
    context.interpolationQuality = .high
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: box, height: box))
    // Middle of a wide picture. In a tall one faces sit above the middle, so keep more of the top.
    context.draw(image, in: CGRect(x: (box - w) / 2, y: (box - h) * 0.7, width: w, height: h))
    guard let square = context.makeImage() else { return nil }
    let data = NSMutableData()
    guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(out, square, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(out) ? data as Data : nil
  }
}
