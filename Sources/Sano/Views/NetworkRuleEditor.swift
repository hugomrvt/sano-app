import SwiftUI
import SanoCore

// MARK: - Network rule editor

/// Identifiable wrapper so a `NetworkWatchRule` can drive a `.sheet(item:)`.
struct NetworkRuleEditorTarget: Identifiable {
    let rule: NetworkWatchRule
    var id: UUID { rule.id }
}

/// The outcome the network rule editor hands back. There is no delete case — the
/// rule set is fixed at one per `NetworkWatchKind`; users disable rather than remove,
/// and "Restore defaults" re-seeds the pair.
enum NetworkRuleEditorResult {
    case save(NetworkWatchRule)
}

/// Modal editor for one network-watch rule: an enable toggle, an anti-noise cooldown,
/// and — for the outbound kind only — an allowlist of known-good hosts / IPs the
/// watcher must never flag (one per line). The kind itself is fixed (it identifies the
/// rule), so it is shown as the title rather than an editable field.
struct NetworkRuleEditorSheet: View {
    @Environment(\.localization) private var loc
    @Environment(\.dismiss) private var dismiss

    let rule: NetworkWatchRule
    let onCommit: (NetworkRuleEditorResult) -> Void

    @State private var enabled: Bool
    @State private var cooldown: Double
    @State private var allowlistText: String

    init(rule: NetworkWatchRule, onCommit: @escaping (NetworkRuleEditorResult) -> Void) {
        self.rule = rule
        self.onCommit = onCommit
        _enabled = State(initialValue: rule.enabled)
        _cooldown = State(initialValue: rule.cooldownSeconds)
        _allowlistText = State(initialValue: rule.allowlist.joined(separator: "\n"))
    }

    /// Allowlisting only makes sense for the outbound kind; a listener has no remote
    /// peer to compare against a known-good list.
    private var showsAllowlist: Bool { rule.kind == .newOutboundPublic }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().overlay(Theme.Stroke.hairline)

            Form {
                Section {
                    Toggle(loc[.networkRuleEnabled], isOn: $enabled)
                        .tint(Theme.Semantic.brand)
                    cooldownStepper
                }

                if showsAllowlist {
                    Section {
                        TextEditor(text: $allowlistText)
                            .font(Theme.Typo.body)
                            .monospaced()
                            .frame(minHeight: 120)
                            .scrollContentBackground(.hidden)
                    } header: {
                        Text(loc[.networkRuleAllowlist])
                    } footer: {
                        Text(loc[.networkRuleAllowlistHint])
                            .font(.caption)
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider().overlay(Theme.Stroke.hairline)
            actionBar
        }
        .frame(width: 460, height: showsAllowlist ? 460 : 280)
        .background(Theme.Surface.base)
    }

    private var titleBar: some View {
        HStack {
            Text(NetworkRuleFormat.kindLabel(rule.kind, loc))
                .font(Theme.Typo.title)
                .foregroundStyle(Theme.Ink.primary)
            Spacer()
        }
        .padding(Theme.Space.l)
    }

    private var cooldownStepper: some View {
        HStack {
            Text(loc[.networkRuleCooldown])
            Spacer()
            Text(cooldown <= 0 ? loc[.alertsNoCooldown] : AlertFormat.compactSeconds(cooldown, loc))
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
                .frame(minWidth: 80, alignment: .trailing)
            Stepper(loc[.networkRuleCooldown], value: $cooldown, in: 0...3600, step: stepSize(for: cooldown))
                .labelsHidden()
        }
    }

    /// Coarser steps as the value grows so the stepper stays usable across 0–3600 s.
    private func stepSize(for value: Double) -> Double {
        switch value {
        case ..<60: 15
        case ..<300: 30
        default: 60
        }
    }

    private var actionBar: some View {
        HStack(spacing: Theme.Space.m) {
            Spacer()
            Button(loc[.alertsRuleCancel]) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(loc[.alertsRuleSave]) { commit() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(Theme.Semantic.brand)
        }
        .padding(Theme.Space.l)
    }

    private func commit() {
        var updated = rule
        updated.enabled = enabled
        updated.cooldownSeconds = max(0, cooldown)
        updated.allowlist = showsAllowlist ? Self.parseAllowlist(allowlistText) : rule.allowlist
        onCommit(.save(updated))
        dismiss()
    }

    /// Split the editor text into a clean host/IP list: one per line, trimmed, empties
    /// dropped, duplicates removed (first occurrence wins, preserving entry order).
    static func parseAllowlist(_ text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let host = raw.trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty, seen.insert(host).inserted else { continue }
            result.append(host)
        }
        return result
    }
}

// MARK: - Network formatting

/// Localized labels + summaries for network-watch rules in the editor list.
/// `@MainActor` because every helper reads the `@MainActor` `Localization` (same
/// pattern as `AlertFormat`); these are only ever called from SwiftUI view bodies.
@MainActor
enum NetworkRuleFormat {
    static func kindLabel(_ kind: NetworkWatchKind, _ loc: Localization) -> String {
        switch kind {
        case .newListener:       loc[.networkRuleKindNewListener]
        case .newOutboundPublic: loc[.networkRuleKindNewOutbound]
        }
    }

    /// One-line summary under the kind label: the cooldown, plus an allowlist count
    /// for the outbound kind when the user has entries.
    static func summary(_ rule: NetworkWatchRule, _ loc: Localization) -> String {
        let cooldown = rule.cooldownSeconds <= 0
            ? loc[.alertsNoCooldown]
            : AlertFormat.compactSeconds(rule.cooldownSeconds, loc)
        var parts = ["\(loc[.networkRuleCooldown]) · \(cooldown)"]
        if rule.kind == .newOutboundPublic, !rule.allowlist.isEmpty {
            parts.append("\(loc[.networkRuleAllowlist]) · \(rule.allowlist.count)")
        }
        return parts.joined(separator: "   ")
    }
}
