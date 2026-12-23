import Foundation
import Security
import os

/// Publishes the same glance to Application Support for automation and to the
/// App Group for the sandboxed widget.
public enum SnapshotBridge {

    /// The App Group this process is entitled to, read from its own signature —
    /// the entitlements files are the one source of truth. `nil` when unsigned.
    ///
    /// The id is the macOS-native `<TeamID>.at.mourlev.sano.shared` form: unlike
    /// an iOS-style `group.…` id it needs no provisioning-profile authorization
    /// (macOS 15+ denies the container to a `group.` id the profile doesn't list).
    public static let appGroupID: String? = {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        let groups = SecTaskCopyValueForEntitlement(
            task, "com.apple.security.application-groups" as CFString, nil) as? [String]
        return groups?.first
    }()

    /// Must match `SanoGlanceWidget.kind` in the appex.
    public static let widgetKind = "SanoGlanceWidget"

    /// Filename inside the container. Versionless on purpose — schema evolution is
    /// handled by `GlanceSnapshot.schema`, not by renaming the file.
    private static let fileName = "glance.json"

    private static let automationURL = URL.applicationSupportDirectory
        .appending(path: "Sano").appending(path: fileName)
    private static let automationState = OSAllocatedUnfairLock(initialState: (
        directory: URL?.none, reportedFailure: false))

    private static var widgetURL: URL? {
        guard let appGroupID else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appending(path: fileName)
    }

    /// The return value tells the host whether the widget can reload this snapshot.
    @discardableResult
    public static func write(_ snapshot: GlanceSnapshot) -> Bool {
        write(snapshot, automationURL: automationURL, widgetURL: widgetURL)
    }

    static func write(_ snapshot: GlanceSnapshot, automationURL: URL, widgetURL: URL?) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.nonConformingFloatEncodingStrategy = .convertToString(
                positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
            let data = try encoder.encode(snapshot)
            let directory = automationURL.deletingLastPathComponent()
            do {
                try automationState.withLock { state in
                    guard state.directory != directory else { return }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    state.directory = directory
                }
                try data.write(to: automationURL, options: .atomic)
            } catch {
                automationState.withLock { state in
                    if (error as? CocoaError)?.code == .fileNoSuchFile, state.directory == directory {
                        state.directory = nil
                    }
                    guard !state.reportedFailure else { return }
                    state.reportedFailure = true
                    Diagnostics.shared.report(.glanceBridge, "automation glance write failed", error: error)
                }
            }

            guard let widgetURL else {
                Diagnostics.shared.flag(.appGroupUnavailable)
                return false
            }
            try data.write(to: widgetURL, options: .atomic)
            return true
        } catch {
            Diagnostics.shared.report(.glanceBridge, "glance write failed", error: error)
            return false
        }
    }

    public static func read() -> GlanceSnapshot {
        read(at: widgetURL)
    }

    static func read(at url: URL?) -> GlanceSnapshot {
        decode(at: url) ?? GlanceSnapshot(timestamp: .distantPast)
    }

    /// The app's language also applies to historical readings after the live snapshot expires.
    public static var automationLanguage: AppLanguage {
        decode(at: automationURL)?.languageCode.flatMap(AppLanguage.init(rawValue:)) ?? .preferred
    }

    public static func readLive() -> GlanceSnapshot? {
        readLive(at: automationURL, now: .now)
    }

    static func readLive(at url: URL, now: Date) -> GlanceSnapshot? {
        guard let snapshot = decode(at: url), snapshot.timestamp <= now,
              TelemetryFreshness(lastTick: snapshot.timestamp, now: now) == .live else { return nil }
        return snapshot
    }

    private static func decode(at url: URL?) -> GlanceSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        guard let snapshot = try? decoder.decode(GlanceSnapshot.self, from: data),
              snapshot.schema == GlanceSnapshot.schemaVersion else { return nil }
        return snapshot
    }
}
