import SwiftUI
import SanoCore

/// Code-based localization service. No `.xcstrings` / resource bundle, so it builds
/// and resolves identically under `swift build` and `xcodebuild`.
///
/// `@MainActor @Observable`: mutating `language` re-renders every view that read a
/// string (or `language`) because the property is observed. The choice is persisted
/// to `UserDefaults` (`sano.language`) on change.
@MainActor
@Observable
public final class Localization {

    /// Process-wide instance the app injects at the scene root.
    public static let shared = Localization()

    /// `UserDefaults` key for the persisted language choice.
    public static let storageKey = AppLanguage.storageKey

    /// Active language. Flipping it re-renders observers and persists the choice.
    public var language: AppLanguage {
        didSet {
            guard oldValue != language else { return }
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
        }
    }

    public init() {
        language = .preferred
    }

    // MARK: Lookup

    /// Locale that matches the active language, for `FormatStyle` callers.
    public var locale: Locale { language.locale }

    /// Typed lookup: `loc[.cpuCardLoad]`.
    public subscript(_ key: LocKey) -> String {
        language[key]
    }

    /// String-keyed lookup: `loc["cpu.header"]`. Falls back to the raw key when no
    /// `LocKey` matches (so an unknown key renders visibly rather than crashing).
    public subscript(_ rawKey: String) -> String {
        guard let key = LocKey(rawValue: rawKey) else { return rawKey }
        return self[key]
    }

    /// Convenience alias mirroring the common `loc.t("key")` idiom.
    public func t(_ key: LocKey) -> String { self[key] }
    public func t(_ rawKey: String) -> String { self[rawKey] }

    /// Format a template string that contains positional specifiers (e.g.
    /// `cpu.cores` → `"%d logical cores"`). Uses the active locale so grouping /
    /// decimal separators match.
    public func string(_ key: LocKey, _ args: CVarArg...) -> String {
        String(format: self[key], locale: locale, arguments: args)
    }
}

// MARK: - Environment injection

private struct LocalizationEnvironmentKey: EnvironmentKey {
    // SwiftUI reads environment defaults on the main actor, so it is safe to resolve
    // the main-actor-isolated `shared` here. The app injects the same instance at the
    // scene root; this default just keeps previews / unattached views working.
    static var defaultValue: Localization {
        MainActor.assumeIsolated { Localization.shared }
    }
}

public extension EnvironmentValues {
    /// The active `Localization`. Read with `@Environment(\.localization)`.
    var localization: Localization {
        get { self[LocalizationEnvironmentKey.self] }
        set { self[LocalizationEnvironmentKey.self] = newValue }
    }
}

public extension View {
    /// Inject a `Localization` into the environment subtree.
    func localization(_ loc: Localization) -> some View {
        environment(\.localization, loc)
    }
}

// MARK: - Trivial localized Text

/// Drop-in `Text` that resolves a `LocKey` against the environment's `Localization`
/// and re-renders when the language flips. Use for static labels:
/// `LocalizedText(.cpuCardLoad)`.
public struct LocalizedText: View {
    @Environment(\.localization) private var loc
    private let key: LocKey

    public init(_ key: LocKey) { self.key = key }

    public var body: some View {
        Text(loc[key])
    }
}
