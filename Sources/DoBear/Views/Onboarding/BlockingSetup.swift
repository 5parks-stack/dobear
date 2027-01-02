import DoBearCore
import DoBearFocus
import SwiftUI

/// Setup's "Block during focus": apps work on their own, websites need the Chrome extension.
struct BlockingSetup: View {
  @Binding var preset: BlockPreset
  let apps: [InstalledApp]?
  let pairing: BrowserPairing
  var onSearching: (Bool) -> Void = { _ in }
  var onEditingSite: (Bool) -> Void = { _ in }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      OBLabel(text: "Block during focus")
      OBCard {
        VStack(alignment: .leading, spacing: 10) {
          BlockingHeader(title: "Apps", status: preset.apps.isEmpty ? "" : "\(preset.apps.count) chosen",
                         detail: "Works straight away. No extension needed.")
          AppPicker(preset: $preset, apps: apps, onSearching: onSearching)
        }
      }
      WebsitesSetup(preset: $preset, pairing: pairing, onEditing: onEditingSite)
    }
  }
}

struct BlockingHeader: View {
  let title: String
  let status: String
  let detail: String
  var dot = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
        Spacer()
        if dot { Circle().fill(Theme.ok).frame(width: 7, height: 7) }
        Text(status).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
      }
      Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// Follows the pairing and saves the extension folder; `WebsitesCard` draws it.
struct WebsitesSetup: View {
  @Binding var preset: BlockPreset
  @ObservedObject var pairing: BrowserPairing
  var onEditing: (Bool) -> Void = { _ in }
  @State private var hasChrome = true
  @State private var cancelled = false
  @State private var expired = false
  @State private var saved = false
  @State private var problem: String?

  var body: some View {
    WebsitesCard(
      preset: $preset, paired: pairing.paired, code: pairing.code, expired: expired,
      problem: pairing.failed ? "Couldn’t save the pairing. Try again." : problem,
      saved: saved, hasChrome: hasChrome,
      download: download,
      getCode: { cancelled = false; expired = false; pairing.begin() },
      cancel: { cancelled = true; pairing.cancel() },
      onEditing: onEditing)
    .onAppear {
      hasChrome = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"]
        .contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }
    // A code that goes away on its own has run out, or was typed wrongly too often.
    .onChange(of: pairing.code) { old, new in
      if old != nil && new == nil && !cancelled && !pairing.paired { expired = true }
    }
  }

  private func download() {
    problem = nil
    saved = false
    guard let source = ExtensionFolder.bundled(in: Bundle.main.resourceURL) else {
      problem = ExtensionFolder.Failure.missing.errorDescription
      return
    }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = ExtensionFolder.savedName
    panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    panel.canCreateDirectories = true
    panel.message = "Keep this folder. Chrome runs the extension from it."
    panel.begin { response in
      guard response == .OK, let destination = panel.url else { return }
      do {
        try ExtensionFolder.copy(from: source, to: destination)
        saved = true
        NSWorkspace.shared.activateFileViewerSelecting([destination])
      } catch {
        problem = error.localizedDescription
      }
    }
  }
}

struct WebsitesCard: View {
  @Binding var preset: BlockPreset
  let paired: Bool
  let code: String?
  var expired = false
  var problem: String?
  var saved = false
  var hasChrome = true
  var download: () -> Void = {}
  var getCode: () -> Void = {}
  var cancel: () -> Void = {}
  var onEditing: (Bool) -> Void = { _ in }
  @State private var draft = ""
  @State private var invalid = false
  @State private var copied = false
  @FocusState private var typing: Bool

  static let suggested = ["youtube.com", "instagram.com", "tiktok.com", "reddit.com", "x.com", "facebook.com", "netflix.com"]

  var body: some View {
    OBCard {
      VStack(alignment: .leading, spacing: 10) {
        BlockingHeader(
          title: "Websites", status: paired ? "Paired" : "Not set up",
          detail: paired ? "Blocked in Chrome during focus." : "Chrome only. Needs the DoBear Blocker extension, installed separately.",
          dot: paired)
        sites
        if invalid { note("That doesn’t look like a website. Try example.com.") }
        if !paired {
          if !hasChrome {
            OBBanner(text: "Google Chrome isn’t on this Mac yet. Install it first to block websites. Apps can be blocked without it.")
          } else if !preset.domains.isEmpty {
            OBBanner(text: "Chosen sites won’t be blocked until you pair the extension.")
          }
          steps
        }
      }
    }
  }

  private var sites: some View {
    FlowLayout(spacing: 6, lineSpacing: 6) {
      ForEach(Self.suggested + preset.domains.filter { !Self.suggested.contains($0) }, id: \.self) { domain in
        let on = preset.domains.contains(domain)
        Button {
          if on { preset.domains.removeAll { $0 == domain } } else { preset.domains.append(domain) }
        } label: {
          HStack(spacing: 6) {
            SiteIconView(size: 13)
            Text(domain)
            if on { Image(systemName: "nosign").font(.system(size: 9, weight: .bold)) }
          }
        }
        .buttonStyle(OBChipStyle(selected: on))
        .accessibilityAddTraits(on ? .isSelected : [])
      }
      TextField("", text: $draft, prompt: Text("Add site").foregroundStyle(Theme.faint))
        .textFieldStyle(.plain).font(.system(size: 13)).frame(width: 130, height: 32).focusEffectDisabled()
        .focused($typing)
        .accessibilityLabel("Add site")
        .onChange(of: typing) { onEditing(typing) }
        .onChange(of: draft) { if !draft.isEmpty { invalid = false } }
        // Continue takes a website still in the field.
        .onDisappear { add(); onEditing(false) }
        .onSubmit(add)
    }
  }

  private var steps: some View {
    VStack(alignment: .leading, spacing: 0) {
      step(1, saved ? "Saved. Keep the folder where it is." : "Save the extension folder, and keep it there.") {
        Button("Download extension", action: download).buttonStyle(OBChipStyle())
      }
      step(2, "In Chrome, open chrome://extensions. Turn on Developer mode, click Load unpacked and choose the folder.") {
        Button(copied ? "Copied" : "Copy address") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("chrome://extensions", forType: .string)
          copied = true
        }.buttonStyle(OBChipStyle())
      }
      step(3, "Get a code. Then click DoBear Blocker in Chrome’s Extensions menu and enter it.") {
        if code != nil {
          Button("Cancel", action: cancel).buttonStyle(OBQuietStyle())
        } else {
          Button(expired ? "Get new code" : "Get code", action: getCode).buttonStyle(OBChipStyle())
        }
      }
      if let code {
        HStack(spacing: 10) {
          Text(code).font(.system(size: 22, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.ink)
            .textSelection(.enabled).privacySensitive()
          Text("Valid for 2 minutes").font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .padding(.leading, 30).padding(.bottom, 10)
      } else if expired {
        note("That code no longer works.").padding(.leading, 30).padding(.bottom, 10)
      }
      if let problem { OBBanner(text: problem).padding(.bottom, 10) }
      Hairline()
      HStack {
        Text("Optional. You can finish setup without it.").font(.system(size: 12)).foregroundStyle(Theme.muted)
        Spacer()
        Button {
          NSWorkspace.shared.open(URL(string: "https://dobear.app/install#chrome")!)
        } label: {
          HStack(spacing: 4) { Text("Install guide"); Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)) }
        }
        .buttonStyle(OBQuietStyle())
      }
      .padding(.top, 8)
    }
  }

  private func step<Action: View>(_ number: Int, _ text: String, @ViewBuilder action: () -> Action) -> some View {
    VStack(spacing: 0) {
      Hairline()
      HStack(spacing: 10) {
        Text("\(number)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink2)
          .frame(width: 20, height: 20).background(Circle().fill(Theme.canvas))
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.ink)
          .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        action().fixedSize()
      }
      .padding(.vertical, 10)
    }
  }

  private func note(_ text: String) -> some View {
    Text(text).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
  }

  private func add() {
    guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    guard let site = siteName(draft) else { invalid = true; return }
    if !preset.domains.contains(site) { preset.domains.append(site) }
    draft = ""
  }
}
