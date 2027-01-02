import AppKit
import Carbon
import ServiceManagement

public struct InstalledApp: Identifiable, @unchecked Sendable {
    public let id: String
    public let name: String
    public let icon: NSImage
    public let group: AppGroup?
    public init(id: String, name: String, icon: NSImage, group: AppGroup?) {
        self.id = id; self.name = name; self.icon = icon; self.group = group
    }
    public var entry: AppEntry { AppEntry(id: id, name: name, group: group) }
}
public enum AppCatalog {
    /// Reading every bundle takes a moment, so pages ask for the list off the main thread.
    public static func load() async -> [InstalledApp] {
        await Task.detached(priority: .userInitiated) { installed() }.value
    }
    public static func installed() -> [InstalledApp] {
        let manager = FileManager.default
        let roots = [URL(fileURLWithPath: "/Applications"), manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications"), URL(fileURLWithPath: "/System/Applications")]
        var apps: [String: InstalledApp] = [:]
        for root in roots {
            guard let files = manager.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants,.skipsHiddenFiles]) else { continue }
            for case let url as URL in files where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, apps[id] == nil else { continue }
                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? url.deletingPathExtension().lastPathComponent
                apps[id] = InstalledApp(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path),
                                        group: AppGroups.group(bundleID: id, name: name, category: bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String))
            }
        }
        return apps.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

public enum LoginItem {
    public static var status: SMAppService.Status { SMAppService.mainApp.status }
    @discardableResult public static func setEnabled(_ enabled: Bool) -> Bool {
        do {
            if enabled && status != .enabled { try SMAppService.mainApp.register() }
            if !enabled && status != .notRegistered { try SMAppService.mainApp.unregister() }
            return true
        } catch { return false }
    }
}

public final class GlobalHotKeys {
    private var handler: EventHandlerRef?
    private var keys: [EventHotKeyRef] = []
    private let actions: [() -> Void]
    public private(set) var failedKeys: [String] = []
    public init(quickCapture: @escaping () -> Void, toggleWidget: @escaping () -> Void, showMain: @escaping () -> Void) {
        actions = [quickCapture, toggleWidget, showMain]
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let pointer, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == 0x4f54524b, key.id < 3 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalHotKeys>.fromOpaque(pointer).takeUnretainedValue().actions[Int(key.id)]()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { failedKeys = ["A","F","O"]; return }
        for (i, code) in [kVK_ANSI_A,kVK_ANSI_F,kVK_ANSI_O].enumerated() {
            var key: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(code), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: 0x4f54524b, id: UInt32(i)), GetApplicationEventTarget(), 0, &key)
            if status == noErr, let key { keys.append(key) } else { failedKeys.append(["A","F","O"][i]) }
        }
    }
    deinit { for key in keys { UnregisterEventHotKey(key) }; if let handler { RemoveEventHandler(handler) } }
}
