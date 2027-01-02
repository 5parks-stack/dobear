import Foundation
import os

/// Thin os.Logger wrapper (Round 1). Use instead of silent `try?` where a failure matters.
/// View in Console.app with subsystem `app.dobear.mac`.
public enum Log {
    public static let appIdentifier = "app.dobear.mac"
    public static let subsystem = Bundle.main.bundleIdentifier ?? appIdentifier
    public static let store = Logger(subsystem: subsystem, category: "store")
    public static let sync = Logger(subsystem: subsystem, category: "sync")
    public static let app = Logger(subsystem: subsystem, category: "app")

    /// Runs `body`; on failure logs `what` with the error to `logger` and returns nil.
    @discardableResult
    public static func attempt<T>(_ what: String, _ logger: Logger = Log.app, _ body: () throws -> T) -> T? {
        do { return try body() } catch {
            logger.error("\(what, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
