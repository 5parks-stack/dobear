import SwiftUI

struct BrandHeader: View {
  let title: String
  init(_ title: String) { self.title = title }

  var body: some View {
    HStack(spacing: 9) {
      BearMark(mood: .alert, size: 26, tile: true).accessibilityHidden(true)
      Text(title).font(Theme.Font.heading).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
    }
  }
}

struct AboutDoBear: View {
  var version = ReleaseVersion.label
  var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

  var body: some View {
    VStack(spacing: 8) {
      BearMark(mood: .alert, size: 80, tile: true).padding(.bottom, 6)
      Text("DoBear").font(Theme.Font.title).foregroundStyle(Theme.ink)
      Text("Version " + version + (build.isEmpty ? "" : " (\(build))"))
        .font(Theme.Font.ui).foregroundStyle(Theme.muted).textSelection(.enabled)
      Button("Send feedback") { SupportMail.open() }.buttonStyle(.ds(.ghost, size: .small)).help(SupportMail.address)
    }
    .padding(32).frame(width: 300).background(Theme.surface)
  }
}

struct PromptCard<Content: View, Footer: View>: View {
  let title: String
  var width: CGFloat = 390
  var inset: CGFloat = 18
  var close: (() -> Void)? = nil
  var inline = false
  @ViewBuilder var content: () -> Content
  @ViewBuilder var footer: () -> Footer

  private var rows: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !inline {
        HStack {
          BrandHeader(title)
          Spacer()
          if let close { IconButton("xmark", label: "Dismiss", size: 24, action: close).keyboardShortcut(.cancelAction).padding(.trailing, -7) } // the cross itself meets the edge
        }
      }
      content()
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        footer()
      }
    }.font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
  }

  var body: some View {
    if inline { rows }
    else { rows.padding(inset).frame(width: width).surface(radius: Theme.Radius.card) }
  }
}
