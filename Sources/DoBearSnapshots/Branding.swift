import AppKit
import SwiftUI
import DoBearCore

/// Offscreen copy review. The system About panel and Chrome are represented by their text.
@MainActor enum Branding {
  static func render() throws {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let output = root.appending(path: "snapshots/branding")
    let scratch = FileManager.default.temporaryDirectory.appending(path: "dobear-\(UUID())")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let store = DataStore(fileURL: scratch.appending(path: "demo.json"))
    let env = AppEnvironment(store: store)
    func save<V: View>(_ view: V, _ name: String) throws {
      let renderer = ImageRenderer(content: view.padding(20).background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .light).environmentObject(env).environmentObject(store))
      renderer.scale = 2
      guard let image = renderer.cgImage,
            let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      else { throw CocoaError(.fileWriteUnknown) }
      try bytes.write(to: output.appending(path: name + ".png"))
    }
    try save(SidebarHeader().frame(width: 202), "sidebar")
    try save(CoachSetupCard().frame(width: 560).fixedSize(horizontal: false, vertical: true), "settings")
    let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appending(path: "Resources/Info.plist")),
                                                          format: nil) as! [String: Any]
    try save(VStack(spacing: 8) {
      Image(nsImage: NSImage(contentsOf: root.appending(path: "Resources/AppIcon.icns"))!).resizable().frame(width: 96, height: 96)
      Text(info["CFBundleDisplayName"] as! String).font(.title.bold())
      Text("Version " + ReleaseVersion.label(info: info) + " (\(info["CFBundleVersion"]!))").foregroundStyle(.secondary)
    }.frame(width: 240), "about")
    let html = try String(contentsOf: root.appending(path: "ChromeExtension/options.html"), encoding: .utf8)
    func content(_ tag: String) -> String {
      html.components(separatedBy: "<" + tag).last!.components(separatedBy: ">")[1].components(separatedBy: "<")[0]
    }
    try save(VStack(alignment: .leading, spacing: 12) {
      Image(nsImage: NSImage(contentsOf: root.appending(path: "ChromeExtension/icon48.png"))!)
      Text(content("h1")).font(.title.bold())
      Text(content("p role")).foregroundStyle(.secondary).padding(.bottom, 12)
      Text(content("label"))
      HStack {
        Text(html.components(separatedBy: "placeholder=\"").last!.components(separatedBy: "\"")[0])
          .font(.body.monospaced()).foregroundStyle(.secondary).padding(10).frame(width: 226, alignment: .leading)
          .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary))
        Text(content("button")).padding(10).foregroundStyle(.white).background(Color.black, in: RoundedRectangle(cornerRadius: 8))
      }
    }.font(.system(size: 15)).padding(12), "options")
  }
}
