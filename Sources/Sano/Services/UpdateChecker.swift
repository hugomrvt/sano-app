import Foundation
import Observation

/// A single entry in the appcast feed the in-app update checker consumes.
///
/// The feed is a tiny JSON document (one current/latest entry, or an array the checker
/// reduces to the newest applicable one) so it can be hosted as a static file with no
/// server. Sparkle can be swapped in later (online) for delta/auto-install; this model
/// intentionally mirrors the handful of fields Sparkle's appcast also carries so the
/// migration is mechanical.
///
/// Schema (all keys lowerCamelCase):
/// ```json
/// {
///   "version":      "142",          // CFBundleVersion — the build number, monotonic
///   "shortVersion": "1.4.2",        // CFBundleShortVersionString — marketing version
///   "url":          "https://…/Sano-1.4.2.dmg",
///   "notes":        "Fixes …",      // optional release notes (plain text or URL)
///   "minMacOS":     "14.0"          // optional minimum macOS, dotted
/// }
/// ```
public struct AppcastEntry: Codable, Sendable, Equatable, Identifiable {

    /// `CFBundleVersion` of the published build (monotonic build number). Used as the
    /// primary ordering key when comparing against the running build.
    public var version: String

    /// `CFBundleShortVersionString` of the published build (marketing version, e.g.
    /// `"1.4.2"`). Shown to the user and used for human-readable comparison.
    public var shortVersion: String

    /// Direct download URL for the published artifact (typically a signed/notarized DMG).
    public var url: URL

    /// Optional release notes — plain text shown inline, or a URL the UI can link out to.
    public var notes: String?

    /// Optional minimum macOS version (dotted, e.g. `"14.0"`). When present, the checker
    /// can hide an update the running OS is too old to install.
    public var minMacOS: String?

    public var id: String { version }

    public init(
        version: String,
        shortVersion: String,
        url: URL,
        notes: String? = nil,
        minMacOS: String? = nil
    ) {
        self.version = version
        self.shortVersion = shortVersion
        self.url = url
        self.notes = notes
        self.minMacOS = minMacOS
    }
}

/// The observable state the Settings UI binds to. Drives the "Check for updates"
/// button, the result line, and the "download" affordance.
public enum UpdateCheckState: Sendable, Equatable {
    /// No check has run, or the last result has been cleared.
    case idle
    /// A check is in flight (button shows a spinner).
    case checking
    /// The running build is the newest the feed advertises.
    case upToDate
    /// A newer build is available; carries the entry the "Download" action opens.
    case updateAvailable(AppcastEntry)
    /// The last check could not complete; carries a short, user-facing reason.
    case failed(String)
}

/// Errors the checker raises internally and maps to a short `.failed` reason. Kept
/// minimal — the surrounding "Couldn't check for updates: %@" copy is localized; this
/// supplies only the technical tail.
public enum UpdateCheckError: Error, Sendable, Equatable {
    /// The feed responded with a non-2xx HTTP status.
    case httpStatus(Int)

    /// A terse, user-facing tail for the `.failed` reason.
    var shortDescription: String {
        switch self {
        case .httpStatus(let code): "feed returned HTTP \(code)"
        }
    }
}

/// In-app update checker — a Sparkle-free, opt-in appcast poller.
///
/// `@MainActor @Observable` so the Settings UI re-renders as `state` transitions.
/// `checkForUpdates()` is fully wired: when `isEnabled` and a valid `feedURL` are set it
/// fetches the appcast JSON over `URLSession` — the ONLY network egress the app makes,
/// exactly like the public-IP request, and entirely gated behind the user's opt-in — then
/// settles on `.upToDate`, `.updateAvailable(entry)`, or `.failed(reason)`. When disabled
/// (or no feed configured) it performs no request at all, so the opt-in guarantee holds
/// regardless of how it is invoked.
///
/// It is deliberately NOT owned by the periodic monitor / `SystemMonitorHost`: a check
/// runs only on an explicit user action (`checkNow()`) or an opt-in timer
/// (`autoCheckLoop()`), never in the background scan loop, so it adds nothing to the
/// steady-state CPU budget.
@MainActor
@Observable
public final class UpdateChecker {

    /// Default cadence for `autoCheckLoop` when the caller doesn't override it.
    public static let defaultAutoCheckIntervalHours: Double = 24

    /// Current checker state. Read-only to callers; mutated only by `checkForUpdates()`.
    public private(set) var state: UpdateCheckState = .idle

    /// Timestamp of the last completed network attempt (success or failure). `nil` until
    /// the first check runs. AppServices persists each completion.
    public private(set) var lastCheck: Date?
    @ObservationIgnored public var onCheckCompleted: ((Date) -> Void)?
    @ObservationIgnored private var autoCheckTask: Task<Void, Never>?

    /// The appcast feed URL to fetch. Seeded from `AppSettings.updateFeedURL`; an empty
    /// string means "no feed configured" and `checkForUpdates()` short-circuits.
    public var feedURL: String

    /// Whether the checker is permitted to reach the network. Mirrors
    /// `AppSettings.updateCheckEnabled`; when `false`, `checkForUpdates()` is a no-op so
    /// the opt-in guarantee holds regardless of how it's invoked.
    public var isEnabled: Bool

    private let session: URLSession
    private let bundle: Bundle

    public init(
        feedURL: String = "",
        isEnabled: Bool = false,
        session: URLSession = .shared,
        bundle: Bundle = .main
    ) {
        self.feedURL = feedURL
        self.isEnabled = isEnabled
        self.session = session
        self.bundle = bundle
    }

    /// The running build's marketing version (`CFBundleShortVersionString`), or `nil`
    /// when unavailable (e.g. a bare `swift build` executable with no Info.plist keys).
    public var currentShortVersion: String? {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// The running build number (`CFBundleVersion`), or `nil` when unavailable.
    public var currentBuildVersion: String? {
        bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// Convenience alias for the Settings "Check now" button: runs a single check.
    public func checkNow() async { await checkForUpdates() }

    public func configure(enabled: Bool, automatic: Bool, feedURL: String) {
        autoCheckTask?.cancel()
        isEnabled = enabled
        self.feedURL = feedURL
        reset()
        guard enabled, automatic else { return }
        autoCheckTask = Task { await autoCheckLoop() }
    }

    /// Run a single update check.
    ///
    /// Honors the opt-in gate: returns immediately with **no egress** when `isEnabled` is
    /// `false` or no feed is configured. With a valid `http`/`https` feed URL it
    /// transitions `.checking` → fetches the appcast over `URLSession` → settles on
    /// `.upToDate`, `.updateAvailable(entry)`, or `.failed(reason)`. `lastCheck` is stamped
    /// whenever a network attempt completes (success or failure) so the UI can show
    /// "Last checked …".
    public func checkForUpdates() async {
        guard !Task.isCancelled else { return }
        guard isEnabled else { state = .idle; return }

        let requestedFeed = feedURL
        let trimmed = requestedFeed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { state = .idle; return }           // no feed configured
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            state = .failed("invalid feed URL")                         // config error, no egress
            return
        }

        state = .checking
        let result: UpdateCheckState
        do {
            let entry = try await fetchAppcast(from: url)
            if let entry, isNewer(entry) {
                result = .updateAvailable(entry)
            } else {
                result = .upToDate
            }
        } catch {
            result = .failed(Self.reason(for: error))
        }
        guard !Task.isCancelled, isEnabled, feedURL == requestedFeed else { return }
        state = result
        let completed = Date()
        lastCheck = completed
        onCheckCompleted?(completed)
    }

    /// Opt-in auto-check timer: check once immediately, then every `intervalHours` until
    /// the surrounding `Task` is cancelled. Each pass re-enters `checkForUpdates`, which
    /// re-evaluates the `isEnabled` gate, so the loop stays a no-op while disabled. Driven
    /// by a caller-owned `Task` (e.g. a SwiftUI `.task(id:)` keyed on the toggles, or an
    /// app-launch task) — deliberately separate from the periodic monitor loop, adding no
    /// steady-state cost beyond one request per interval.
    public func autoCheckLoop(intervalHours: Double = UpdateChecker.defaultAutoCheckIntervalHours) async {
        await checkForUpdates()
        while !Task.isCancelled {
            let seconds = max(intervalHours, 1) * 3600
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { break }
            await checkForUpdates()
        }
    }

    /// Clear any result back to `.idle` (e.g. after toggling the feature off).
    public func reset() { state = .idle }

    // MARK: - Internals

    /// Fetch and decode the appcast, returning the newest entry the running OS can
    /// install (`minMacOS` honored), or `nil` when the feed advertises nothing
    /// applicable. The feed may be a single object **or** an array; an array is reduced to
    /// the newest installable entry (by build `version`, falling back to `shortVersion`).
    /// Throws on transport, HTTP-status, or decode failures so `checkForUpdates` can
    /// surface `.failed`.
    private func fetchAppcast(from url: URL) async throws -> AppcastEntry? {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData    // always compare against the live feed
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateCheckError.httpStatus(http.statusCode)
        }

        let decoder = JSONDecoder()
        let entries: [AppcastEntry]
        if let single = try? decoder.decode(AppcastEntry.self, from: data) {
            entries = [single]
        } else {
            entries = try decoder.decode([AppcastEntry].self, from: data)
        }

        return entries
            .filter(isInstallable)
            .max { Self.compareVersions(Self.versionKey($0), Self.versionKey($1)) == .orderedAscending }
    }

    /// Whether `entry` can run on the current macOS — its optional `minMacOS` (dotted) is
    /// satisfied by the running OS version. Entries with no `minMacOS` are always eligible.
    private func isInstallable(_ entry: AppcastEntry) -> Bool {
        guard let min = entry.minMacOS?.trimmingCharacters(in: .whitespaces), !min.isEmpty else {
            return true
        }
        return Self.compareVersions(Self.currentMacOSVersion, min) != .orderedAscending
    }

    /// Ordering key for picking the newest entry: the monotonic build number when present,
    /// otherwise the marketing version.
    private static func versionKey(_ entry: AppcastEntry) -> String {
        entry.version.isEmpty ? entry.shortVersion : entry.version
    }

    /// The running macOS version as a dotted string (e.g. `"14.5.0"`), for the `minMacOS`
    /// gate.
    static var currentMacOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// Map a thrown error to a short, user-facing reason for `.failed` (the technical tail
    /// of the localized "Couldn't check for updates: %@" copy).
    static func reason(for error: Error) -> String {
        if let known = error as? UpdateCheckError { return known.shortDescription }
        if error is DecodingError { return "unreadable feed format" }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "no network connection"
            case NSURLErrorTimedOut:
                return "the request timed out"
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
                return "feed host not reachable"
            default:
                break
            }
        }
        return error.localizedDescription
    }

    /// Whether `entry` advertises a build newer than the running one. Prefers the numeric
    /// `CFBundleVersion`; falls back to a dotted comparison of `shortVersion`.
    public func isNewer(_ entry: AppcastEntry) -> Bool {
        if let current = currentBuildVersion {
            switch Self.compareVersions(entry.version, current) {
            case .orderedDescending: return true
            case .orderedAscending:  return false
            case .orderedSame:       break
            }
        }
        guard let currentShort = currentShortVersion else { return true }
        return Self.compareVersions(entry.shortVersion, currentShort) == .orderedDescending
    }

    /// Compare two dotted numeric version strings (`"1.4.2"`, `"142"`) component-wise.
    /// Missing trailing components count as `0`; non-numeric components compare lexically.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsParts = lhs.split(separator: ".", omittingEmptySubsequences: false)
        let rhsParts = rhs.split(separator: ".", omittingEmptySubsequences: false)
        let count = max(lhsParts.count, rhsParts.count)
        for index in 0..<count {
            let l = index < lhsParts.count ? lhsParts[index] : "0"
            let r = index < rhsParts.count ? rhsParts[index] : "0"
            if let li = Int(l), let ri = Int(r) {
                if li != ri { return li < ri ? .orderedAscending : .orderedDescending }
            } else if l != r {
                return l < r ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}
