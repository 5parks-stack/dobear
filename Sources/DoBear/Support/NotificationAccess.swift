import DoBearAI
import DoBearCore
import AppKit
import Combine
import SwiftUI
import UserNotifications

/// Live notification authorization, re-read whenever the app becomes active (bug 2026-11-26: macOS had
/// denied DoBear, `Notifications not allowed (status 1)`, and nothing in the app said so).
@MainActor final class NotificationAccess: ObservableObject {
  static let shared = NotificationAccess()
  @Published private(set) var status: UNAuthorizationStatus?
  /// Runs when notifications become allowed, so reminders skipped until then are booked.
  var allowed: (() -> Void)?
  private var observer: AnyCancellable?
  private init() {
    observer = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in self?.refresh() }
    refresh()
  }
  /// Only a bundled app can talk to the notification center (`swift run`, tests and snapshots can't).
  static var isApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }
  /// Shown when notifications are denied or never asked.
  static func isOff(_ status: UNAuthorizationStatus?) -> Bool { status == .denied || status == .notDetermined }
  var isOff: Bool { Self.isOff(status) }
  /// For the setup tile.
  var state: AccessState { Self.state(status) }
  static func state(_ status: UNAuthorizationStatus?) -> AccessState {
    switch status {
    case nil, .notDetermined: .notDetermined
    case .denied: .denied
    default: .granted
    }
  }
  func refresh() {
    guard Self.isApp else { return }
    Task {
      let s = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
      guard s != status else { return }
      let turnedOn = isOff && !Self.isOff(s)
      status = s
      if turnedOn { allowed?() }
    }
  }
  /// The only place DoBear asks: setup's Notifications tile and the "Turn on" buttons for people who skipped it.
  /// Asks macOS when it never has; otherwise opens DoBear's page in System Settings › Notifications.
  func turnOn() {
    guard Self.isApp else { return }
    if status == .notDetermined {
      Task {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        refresh()
      }
    } else if let id = Bundle.main.bundleIdentifier, let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
      NSWorkspace.shared.open(url)
    }
  }
}

/// "Notifications are off" with a Turn on button; hidden once notifications are allowed.
struct NotificationsOffBanner: View {
  @ObservedObject private var access = NotificationAccess.shared
  var body: some View {
    if access.isOff {
      HStack(spacing: 10) {
        BearMark(mood: .for(context: .notificationsOff), size: 18)
        Text("Notifications are off").font(Theme.Font.uiMedium).foregroundStyle(Tone.warn.text)
        Spacer(minLength: 0)
        Button("Turn on") { access.turnOn() }.buttonStyle(.ds(.secondary, size: .small))
      }
      .padding(.horizontal, 12).padding(.vertical, 8)
      .background(Tone.warn.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
  }
}
