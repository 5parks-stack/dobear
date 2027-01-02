import AppKit
import DoBearCore

/// The kinds of app people usually block. Declared in the order they are suggested.
public enum AppGroup: String, CaseIterable, Sendable {
    case social, games, streaming, music, news, shopping, work
    public var label: String {
        switch self {
        case .social: "Social"
        case .games: "Games"
        case .streaming: "Streaming"
        case .music: "Music"
        case .news: "News"
        case .shopping: "Shopping"
        case .work: "Work chat and mail"
        }
    }
}

/// Sorts apps into groups from what each app says about itself, with a short table for the gaps and mistakes.
public enum AppGroups {
    /// Tools that declare a fun category but are not distractions.
    private static let neverIDs: Set<String> = [
        "com.apple.logic10", "com.apple.mainstage3", "com.apple.garageband10", "com.apple.finalcut", "com.apple.imovieapp",
        "us.zoom.xos", "com.apple.quicktimeplayerx", "com.apple.photobooth", "com.apple.generativeplaygroundapp"
    ]
    private static let neverNames: Set<String> = ["logic pro", "mainstage", "garageband", "final cut pro", "imovie", "zoom", "zoom.us", "quicktime player", "photo booth", "image playground"]

    private static let knownIDs: [String: AppGroup] = [
        "com.apple.mobilesms": .social, "com.apple.facetime": .social, "net.whatsapp.whatsapp": .social,
        "com.hnc.discord": .social, "ru.keepcoder.telegram": .social,
        "com.valvesoftware.steam": .games, "com.epicgames.epicgameslauncher": .games, "net.battle.app": .games,
        "com.apple.tv": .streaming, "com.apple.music": .music, "com.spotify.client": .music,
        "com.apple.podcasts": .streaming, "com.apple.news": .news,
        "com.apple.mail": .work, "com.tinyspeck.slackmacgap": .work, "com.microsoft.outlook": .work,
        "com.microsoft.teams": .work, "com.microsoft.teams2": .work
    ]
    private static let knownNames: [String: AppGroup] = [
        "messages": .social, "facetime": .social, "whatsapp": .social, "messenger": .social, "telegram": .social,
        "discord": .social, "signal": .social, "instagram": .social, "tiktok": .social, "facebook": .social,
        "x": .social, "twitter": .social, "snapchat": .social, "reddit": .social, "threads": .social, "wechat": .social, "line": .social,
        "steam": .games, "epic games launcher": .games, "battle.net": .games, "gog galaxy": .games, "minecraft": .games,
        "roblox": .games, "league of legends": .games,
        "netflix": .streaming, "youtube": .streaming, "twitch": .streaming, "prime video": .streaming, "disney+": .streaming,
        "tv": .streaming, "apple tv": .streaming, "podcasts": .streaming,
        "music": .music, "spotify": .music, "tidal": .music, "deezer": .music, "amazon music": .music,
        "news": .news,
        "amazon": .shopping, "ebay": .shopping, "temu": .shopping, "shein": .shopping, "vinted": .shopping,
        "mail": .work, "slack": .work, "microsoft teams": .work, "microsoft outlook": .work, "spark": .work
    ]

    /// Lower case, without the invisible direction marks some app names carry.
    static func plain(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// nil for anything that isn't usually a distraction. `category` is the bundle's LSApplicationCategoryType.
    public static func group(bundleID: String, name: String, category: String?) -> AppGroup? {
        let id = bundleID.lowercased(), name = plain(name)
        if neverIDs.contains(id) || neverNames.contains(name) { return nil }
        if let known = knownIDs[id] ?? knownNames[name] { return known }
        guard let category = category?.lowercased() else { return nil }
        // Music and video categories are full of work tools, so those rely on the table above.
        let kind = category.replacingOccurrences(of: "public.app-category.", with: "")
        if kind == "games" || kind.hasSuffix("-games") { return .games }
        switch kind {
        case "social-networking": return .social
        case "entertainment": return .streaming
        case "news": return .news
        case "shopping": return .shopping
        default: return nil
        }
    }
}

/// One row the app picker can show.
public struct AppEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let group: AppGroup?
    /// False for a blocked app that is no longer on this Mac.
    public let installed: Bool
    public init(id: String, name: String, group: AppGroup?, installed: Bool = true) {
        self.id = id; self.name = name; self.group = group; self.installed = installed
    }
}

public enum AppFilter: Hashable, Sendable {
    case suggested, all
    case group(AppGroup)
}

/// What the app picker lists, kept free of views so it can be tested.
public struct AppPickerList {
    /// Installed apps by name, without DoBear itself.
    public let installed: [AppEntry]
    /// Blocked apps that are no longer installed.
    public let missing: [AppEntry]
    private let blocked: Set<String>

    public init(apps: [AppEntry], blocked: [String], names: [String: String], ownID: String?, loaded: Bool = true) {
        installed = apps.filter { $0.id != ownID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let present = Set(apps.map(\.id))
        missing = !loaded ? [] : blocked.filter { !$0.isEmpty && $0 != ownID && !present.contains($0) }
            .map { AppEntry(id: $0, name: names[$0] ?? AppNames.fallback($0), group: nil, installed: false) }
        self.blocked = Set(blocked)
    }

    /// Distracting apps, most distracting group first.
    public var suggested: [AppEntry] {
        AppGroup.allCases.flatMap { group in installed.filter { $0.group == group } }
    }

    public func count(_ filter: AppFilter) -> Int {
        switch filter {
        case .suggested: suggested.count
        case .all: installed.count
        case .group(let g): installed.filter { $0.group == g }.count
        }
    }

    /// Suggested, All, then every group that has an app.
    public var filters: [AppFilter] { [.suggested, .all] + AppGroup.allCases.map(AppFilter.group).filter { count($0) > 0 } }

    /// A search looks through every app, whatever the filter.
    public func rows(_ filter: AppFilter, search: String = "") -> [AppEntry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { return (missing + installed).filter { $0.name.localizedCaseInsensitiveContains(query) } }
        switch filter {
        case .suggested:
            let chosen = installed.filter { $0.group == nil && blocked.contains($0.id) }
            return missing + chosen + suggested
        case .all: return missing + installed
        case .group(let g): return installed.filter { $0.group == g }
        }
    }
}

extension BlockPreset {
    /// Adds or removes apps, keeping their names alongside.
    public mutating func setBlocked(_ entries: [AppEntry], _ on: Bool) {
        if on {
            for e in entries {
                if !apps.contains(e.id) { apps.append(e.id) }
                appNames[e.id] = e.name
            }
        } else {
            let ids = Set(entries.map(\.id))
            apps.removeAll { ids.contains($0) }
            for id in ids { appNames[id] = nil }
        }
    }
}
