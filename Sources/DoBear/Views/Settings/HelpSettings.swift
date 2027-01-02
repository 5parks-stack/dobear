import SwiftUI

/// Settings › Help & support: the version, the latest download, how to reach us and our pages.
struct HelpSettings: View {
  @State private var copied = false

  var body: some View {
    PaneTitle("Help & support")
    SettingsGroup {
      FormRow("Version") {
        Text(ReleaseVersion.label).font(Theme.Font.ui).foregroundStyle(Theme.muted).textSelection(.enabled)
      }
      FormRow("Latest version", caption: "Opens dobear.app. DoBear never checks for updates by itself.", divider: false) {
        Button("Download latest version") { DoBearLink.download.open() }.buttonStyle(.ds(.primary, size: .small)).help(DoBearLink.download.address)
      }
    }
    SettingsGroup {
      FormRow("Email support", caption: SupportMail.address) {
        HStack(spacing: 8) {
          Button(copied ? "Copied" : "Copy address") {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(SupportMail.address, forType: .string)
          }
          .task(id: copied) {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
          }
          Button("Email us") { SupportMail.open() }
        }
        .buttonStyle(.ds(.secondary, size: .small))
      }
      FormRow("Install help") { OpenLink("Install help", .installHelp) }
      FormRow("Report a problem", divider: false) { OpenLink("Report a problem", .issues, label: "Open GitHub") }
    }
    SettingsGroup {
      FormRow("Website") { OpenLink("Website", .website, label: "dobear.app") }
      FormRow("Guides") { OpenLink("Guides", .guides) }
      FormRow("Source code") { OpenLink("Source code", .source, label: "Open GitHub") }
      FormRow("YouTube") { OpenLink("YouTube", .youtube) }
      FormRow("Facebook") { OpenLink("Facebook", .facebook) }
      FormRow("Privacy policy") { OpenLink("Privacy policy", .privacy) }
      FormRow("Terms", divider: false) { OpenLink("Terms", .terms) }
    }
  }
}

/// Opens one of our pages in the browser. The tooltip shows the address first.
private struct OpenLink: View {
  let name: String
  let link: DoBearLink
  let label: String
  init(_ name: String, _ link: DoBearLink, label: String = "Open") { self.name = name; self.link = link; self.label = label }
  var body: some View {
    Button(label) { link.open() }.buttonStyle(.ds(.secondary, size: .small))
      .help(link.address).accessibilityLabel("\(name), opens in your browser")
  }
}
