import Foundation

/// Readable names for app identifiers whose app isn't on this Mac (the default private apps, mostly).
public enum AppNames {
    private static let known = [
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7", "com.bitwarden.desktop": "Bitwarden",
        "com.apple.keychainaccess": "Keychain Access", "com.apple.passwords": "Passwords",
        "com.dashlane.dashlanephonefinal": "Dashlane", "me.proton.pass.electron": "Proton Pass", "com.lastpass.lastpass": "LastPass",
    ]
    /// Known identifiers get their name, other `com.maker.app` ones their last part; anything else is already a name.
    public static func fallback(_ id: String) -> String {
        if let name = known[id.lowercased()] { return name }
        let parts = id.split(separator: ".")
        guard parts.count > 2, !id.contains(" "), let last = parts.last else { return id }
        return last.prefix(1).uppercased() + last.dropFirst()
    }
}
