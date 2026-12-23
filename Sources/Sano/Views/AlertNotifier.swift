import Foundation
import SanoCore
import UserNotifications

/// Posts a macOS user notification when an alert rule fires.
///
/// Wraps `UNUserNotificationCenter` with a deliberately forgiving contract: the app
/// is frequently run ad-hoc / unsigned during development, where notification
/// authorization can be denied or the whole subsystem unavailable. Every path here
/// **degrades to a no-op** rather than throwing or crashing — a missing
/// notification must never take down the alert journal, which is the durable record.
///
/// Authorization is **not** requested at init (constructing the notifier must be
/// side-effect-free). Startup silently restores the existing macOS status; only the
/// alert-focused UI may show the system prompt via ``requestAuthorization()``.
///
/// `@MainActor` so it shares isolation with the SwiftUI / `Localization` graph that
/// drives the notification copy.
@MainActor
public final class AlertNotifier: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let categoryID = "sano.incident"
    private nonisolated static let openID = "sano.incident.open"
    private nonisolated static let muteID = "sano.incident.mute"
    private var registeredLanguage: AppLanguage?

    /// Localization used to render the notification title / body in the active
    /// language. Read at post time so a language flip applies to new notifications.
    private let localization: Localization

    /// The notification center, or `nil` when the subsystem could not be reached
    /// (e.g. an unsigned/ad-hoc binary with no bundle). Resolving the center can
    /// trap in that case, so it is obtained defensively and treated as optional.
    private let center: UNUserNotificationCenter?

    /// Cached authorization outcome. `nil` until the existing status is refreshed or
    /// access is requested; `post(for:)` skips delivery unless this is `true`.
    private var isAuthorized: Bool?

    public init(localization: Localization = .shared) {
        self.localization = localization
        // Obtaining the current center on a binary without a valid bundle id can
        // crash inside UserNotifications; guard it so construction is always safe.
        self.center = Bundle.main.bundleIdentifier == nil ? nil : .current()
    }

    func start() {
        center?.delegate = self
        registerCategory()
    }

    private func registerCategory() {
        guard let center, registeredLanguage != localization.language else { return }
        let open = UNNotificationAction(identifier: Self.openID,
                                        title: localization.pick("Open", "Ouvrir"), options: [.foreground])
        let mute = UNNotificationAction(identifier: Self.muteID, title: localization.pick(
            "Mute this rule for 1 h", "Mettre cette règle en sourdine pendant 1 h"))
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.categoryID, actions: [open, mute], intentIdentifiers: []
        )])
        registeredLanguage = localization.language
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                   willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                   didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard let incidentID = UUID(uuidString: request.identifier) else { return }
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier, Self.openID:
            await MenuActions.shared.open(.incident(incidentID))
        case Self.muteID:
            guard let rawID = request.content.userInfo["ruleID"] as? String,
                  let ruleID = UUID(uuidString: rawID) else { return }
            let host = await AppServices.shared.system
            await host.bootstrap()
            await host.alertEngine?.muteForOneHour(ruleID: ruleID)
        default:
            break
        }
    }

    /// Restore an existing authorization without presenting UI. This keeps alerts
    /// working immediately after relaunch for users who already granted access.
    func refreshAuthorizationStatus() async {
        guard let center else {
            isAuthorized = false
            return
        }
        let status = await center.notificationSettings().authorizationStatus
        isAuthorized = status == .authorized || status == .provisional
    }

    /// Request notification authorization from an alert-focused context. Idempotent and
    /// best-effort: any error (denied, restricted, unsigned, subsystem missing) is
    /// swallowed and recorded as "not authorized", after which ``post(for:)`` no-ops.
    /// Never throws, never crashes.
    func requestAuthorization() async {
        guard let center else {
            isAuthorized = false
            return
        }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            isAuthorized = granted
        } catch {
            // Unsigned / ad-hoc builds routinely fail here — treat as "no notifications".
            isAuthorized = false
        }
    }

    /// Post a notification for a fired ``Incident``: title = rule name, body = the
    /// watched metric and the triggering value (localized). A no-op unless
    /// authorization was granted, so it is always safe to call.
    func post(for incident: Incident) {
        guard !incident.bannerMuted, isAuthorized == true, let center else { return }

        let content = UNMutableNotificationContent()
        // A network-watch incident carries its detail in `networkContext`; its
        // threshold fields are inert placeholders, so it gets its own title/body copy.
        if let context = incident.capturedSnapshot.networkContext {
            let (title, body) = networkCopy(for: context)
            content.title = title
            content.body = body
        } else {
            content.title = localization.string(.alertsNotificationTitle, incident.ruleName)
            content.body = localization.string(
                .alertsNotificationBody,
                metricName(incident.metric),
                valueString(incident.triggeringValue, for: incident.metric)
            )
        }
        content.sound = .default
        registerCategory()
        content.categoryIdentifier = Self.categoryID
        content.userInfo = ["ruleID": incident.ruleId.uuidString]

        // Immediate delivery (nil trigger). Unique id per incident so repeated fires
        // never collapse into one notification.
        let request = UNNotificationRequest(
            identifier: incident.id.uuidString,
            content: content,
            trigger: nil
        )
        // Fire-and-forget; an add() failure (e.g. revoked auth) is non-fatal.
        center.add(request, withCompletionHandler: nil)
    }

    // MARK: - Localized copy helpers

    /// Human label for the watched metric, matching the Analytics surface vocabulary.
    private func metricName(_ key: MetricKey) -> String {
        AnalyticsMetricFormat.label(key, localization.language)
    }

    /// Triggering value rendered with its real physical unit, in the active language.
    private func valueString(_ value: Double, for key: MetricKey) -> String {
        AnalyticsMetricFormat.string(value, for: key, language: localization.language)
    }

    /// Localized (title, body) for a network-watch incident. The body names the
    /// offending process and either the listening port (new listener) or the new
    /// remote host (outbound) — the host preferring a reverse-DNS, falling back to the
    /// raw remote address.
    private func networkCopy(for context: NetworkIncidentContext) -> (String, String) {
        let process = context.processName.isEmpty ? "PID \(context.pid)" : context.processName
        switch context.kind {
        case .newListener:
            return (
                localization[.networkNotifyListenerTitle],
                localization.string(.networkNotifyListenerBody, process, String(context.localPort))
            )
        case .newOutboundPublic:
            let host = context.reverseDNS ?? context.remoteAddress ?? "—"
            return (
                localization[.networkNotifyOutboundTitle],
                localization.string(.networkNotifyOutboundBody, process, host)
            )
        }
    }
}
