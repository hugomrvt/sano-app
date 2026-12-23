import Foundation

public enum WelcomePreference {
    private static let seen = "sano.welcome.seen"
    private static let pending = "sano.welcome.pending"

    /// Call before menu-bar migration or any other code that seeds Sano defaults.
    public static func shouldShowAtLaunch(
        in defaults: UserDefaults,
        domain: String = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    ) -> Bool {
        let saved = defaults.persistentDomain(forName: domain) ?? [:]
        guard saved[seen] == nil else { return false }
        if saved[pending] as? Bool == true { return true }
        guard !saved.keys.contains(where: { $0.hasPrefix("sano.") }) else { return false }
        // A quit before dismissal must survive the menu-bar migration seeding defaults.
        defaults.set(true, forKey: pending)
        return true
    }

    public static func markSeen(in defaults: UserDefaults) {
        defaults.set(true, forKey: seen)
        defaults.removeObject(forKey: pending)
    }
}
