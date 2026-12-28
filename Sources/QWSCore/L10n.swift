import Foundation

/// Interface language. Simplified Chinese is the default; English is optional (review 12-26 v2).
/// Only human-readable text changes: command names, JSON keys, reason codes and file formats never do.
public enum Lang: String, Codable, Sendable, CaseIterable {
    case zh
    case en
}

public enum L10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: Lang = .zh

    /// The language used by `tr`. Set once at launch and whenever the user switches.
    public static var current: Lang {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }

    /// `QWS_LANG=en|zh` wins (CLI and tests), then the stored preference, else Chinese.
    public static func resolve(stored: Lang?) -> Lang {
        if let env = ProcessInfo.processInfo.environment["QWS_LANG"]?.lowercased() {
            if env.hasPrefix("en") { return .en }
            if env.hasPrefix("zh") { return .zh }
        }
        return stored ?? .zh
    }

    /// Locale for dates and weekday names.
    public static var locale: Locale { Locale(identifier: current == .en ? "en_US" : "zh_CN") }
}

/// Picks the text for the current language. Both versions sit side by side at the call site, so a missing
/// translation is impossible and the Chinese wording stays the reference.
public func tr(_ zh: String, _ en: String) -> String {
    L10n.current == .en ? en : zh
}
