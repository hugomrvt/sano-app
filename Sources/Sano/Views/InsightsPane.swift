import SwiftUI
import SanoCore

/// Insights: what the Mac has been doing, in plain sentences.
///
/// Sano computes the facts (`InsightRules`) from its own history; Apple Intelligence,
/// when available, only rewords them on device. Without it the same facts show as
/// fixed sentences. Work happens on appear, on Refresh and on a language change,
/// never per telemetry tick; SwiftUI cancels the `.task` when the pane goes away and
/// the pane cancels a pending answer itself.
struct InsightsPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    @State private var refreshID = 0
    @State private var hasHistory: Bool?          // nil = loading
    @State private var facts: [InsightFact] = []
    @State private var text: InsightText?
    /// Language of the text on screen: model text is kept through a rewrite only in it.
    @State private var shownLanguage: AppLanguage?
    @State private var writing = false
    @State private var status: ModelStatus = .needsNewerMacOS
    @State private var loadedAt: Date?

    @State private var freeText = ""
    @State private var answer: (question: String, text: String, byModel: Bool)?
    @State private var answering = false
    @State private var answerTask: Task<Void, Never>?

    var body: some View {
        PaneScaffold { metrics in
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                PaneHeader(status: status == .ready
                           ? loc.pick("On this Mac · Apple Intelligence", "Sur ce Mac · Apple Intelligence")
                           : loc.pick("On this Mac · Fixed sentences", "Sur ce Mac · Phrases fixes")) {
                    if let loadedAt {
                        let time = PaneFormat.clock(loadedAt)
                        Text(loc.pick("Updated \(time)", "Mis à jour à \(time)"))
                            .font(Theme.Typo.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
                }
                PaneSplit(metrics, secondaryWidth: 340, minPrimary: 480) {
                    VStack(alignment: .leading, spacing: Theme.Layout.gap) { primary }
                } secondary: {
                    VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                        if hasHistory == true { askCard }
                        howItWorks
                    }
                }
            }
        }
        .paneRefresh(loc.pick("Refresh", "Actualiser"),
                     help: loc.pick("Read the last 6 hours again (⌘R)", "Relire les 6 dernières heures (⌘R)"),
                     isBusy: writing) { refreshID += 1 }
        .task(id: [refreshID, loc.language == .fr ? 1 : 0]) { await reload() }
        .onDisappear { answerTask?.cancel() }
    }

    // MARK: - Primary

    @ViewBuilder private var primary: some View {
        switch hasHistory {
        case nil:
            // The tile is in place from the start, so nothing jumps when the text lands.
            summaryTile {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text(loc.pick("Reading the last 6 hours…", "Lecture des 6 dernières heures…"))
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
        case false?:
            GroupBox {
                CollectingState(
                    title: loc.pick("Not enough history yet", "Pas encore assez d’historique"),
                    message: loc.pick("Sano needs a few minutes of measurements before it can explain what this Mac has been doing.",
                                      "Sano a besoin de quelques minutes de mesures avant de pouvoir expliquer ce que fait ce Mac."),
                    systemImage: "sparkles")
            }
        case true?:
            if let text {
                summaryTile {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        Text(text.summary)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(Theme.Ink.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 720, alignment: .leading)
                        writtenBy(text.byModel)
                    }
                    // Model text kept through a rewrite recedes until the new text lands.
                    .opacity(writing && text.byModel ? 0.6 : 1)
                }
                if !text.cards.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: Theme.Space.m, alignment: .top)],
                              alignment: .leading, spacing: Theme.Space.m) {
                        ForEach(text.cards) { factTile($0) }
                    }
                    // Model text kept through a rewrite recedes until the new text lands.
                    .opacity(writing && text.byModel ? 0.6 : 1)
                }
            }
        }
    }

    private func summaryTile<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Label(loc.pick("Summary", "Résumé"), systemImage: "sparkles")
                    .font(Theme.Typo.eyebrow)
                    .textCase(.uppercase)
                    .tracking(Theme.Tracking.eyebrow)
                    .foregroundStyle(Theme.Ink.secondary)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Fixed text first, then one cross-fade to the model's wording.
            .contentTransition(.opacity)
            .sanoAnimation(Theme.Motion.value, value: text)
            .accessibilityElement(children: .combine)
        }
    }

    private func factTile(_ card: InsightCard) -> some View {
        GroupBox {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                if let symbol = symbol(for: card) {
                    Image(systemName: symbol)
                        .foregroundStyle(Theme.Ink.secondary)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(card.title)
                        .font(Theme.Typo.headline)
                        .foregroundStyle(Theme.Ink.primary)
                        .accessibilityAddTraits(.isHeader)
                    Text(card.body)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
            .sanoAnimation(Theme.Motion.value, value: card)
            .accessibilityElement(children: .combine)
        }
    }

    /// `InsightWriter` numbers cards by fact index, and the model keeps the ids.
    private func symbol(for card: InsightCard) -> String? {
        guard facts.indices.contains(card.id) else { return nil }
        switch facts[card.id] {
        case .loadEpisode:  return "cpu"
        case .thermalLag:   return "thermometer.medium"
        case .batteryDrain: return "battery.50percent"
        case .correlation:  return "arrow.left.arrow.right"
        }
    }

    private func writtenBy(_ byModel: Bool) -> some View {
        HStack(spacing: Theme.Space.xs) {
            if writing {
                ProgressView().controlSize(.small)
                Text(loc.pick("Apple Intelligence is writing…", "Apple Intelligence rédige…"))
            } else {
                Text(byModel ? loc.pick("Written by Apple Intelligence from Sano’s figures",
                                        "Rédigé par Apple Intelligence à partir des chiffres de Sano")
                             : loc.pick("Fixed sentences from Sano’s figures",
                                        "Phrases fixes à partir des chiffres de Sano"))
            }
        }
        .font(Theme.Typo.caption)
        .foregroundStyle(Theme.Ink.tertiary)
    }

    // MARK: - Ask

    private var askCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if status == .ready {
                    HStack(spacing: Theme.Space.s) {
                        TextField(loc.pick("Ask about this Mac", "Demander à propos de ce Mac"), text: $freeText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(sendFreeText)
                        Button(action: sendFreeText) {
                            Image(systemName: "arrow.up.circle.fill").imageScale(.large)
                        }
                        .buttonStyle(.borderless)
                        .disabled(question.isEmpty || answering)
                        .help(loc.pick("Ask", "Demander"))
                        .accessibilityLabel(loc.pick("Ask", "Demander"))
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Theme.Space.s, alignment: .leading)],
                          alignment: .leading, spacing: Theme.Space.s) {
                    ForEach(InsightQuestion.allCases) { q in
                        Button { ask(q) } label: {
                            Text(q.label(loc.language == .fr))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                if status != .ready {
                    Text(loc.pick("Free questions need Apple Intelligence. The suggested ones are answered with fixed sentences.",
                                  "Les questions libres demandent Apple Intelligence. Les questions proposées reçoivent des phrases fixes."))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if answering || answer != nil {
                    Divider()
                }
                if answering {
                    HStack(spacing: Theme.Space.s) {
                        ProgressView().controlSize(.small)
                        Text(loc.pick("Answering…", "Réponse en cours…")).foregroundStyle(Theme.Ink.secondary)
                        Spacer(minLength: Theme.Space.s)
                        Button(loc.pick("Cancel", "Annuler"), action: cancelAnswer).controlSize(.small)
                    }
                    .font(Theme.Typo.callout)
                }
                if let answer {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(answer.question)
                            .font(Theme.Typo.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(answer.text).fixedSize(horizontal: false, vertical: true)
                        Text(answer.byModel ? "Apple Intelligence" : loc.pick("Fixed sentence", "Phrase fixe"))
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
                    .opacity(answering ? 0.6 : 1)
                    .accessibilityElement(children: .combine)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sanoAnimation(Theme.Motion.outQuick, value: answer?.text)
        } label: {
            SectionHeader(title: loc.pick("Ask a question", "Poser une question"))
        }
    }

    private var question: String { freeText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func sendFreeText() {
        let q = question
        guard !q.isEmpty, !answering else { return }
        freeText = ""
        ask(nil, freeText: q)
    }

    // MARK: - How it works

    private var howItWorks: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(loc.pick("Sano computes the facts: durations, averages, deltas. Apple’s on-device model writes from those numbers, in the app’s language. Nothing leaves this Mac.",
                              "Sano calcule les faits : durées, moyennes, écarts. Le modèle embarqué d’Apple rédige à partir de ces chiffres, dans la langue de l’app. Rien ne quitte ce Mac."))
                Text(loc.pick("Without Apple Intelligence, the same facts appear as fixed sentences.",
                              "Sans Apple Intelligence, les mêmes faits s’affichent avec des phrases fixes."))
                Divider()
                Grid(alignment: .leading, horizontalSpacing: Theme.Space.m, verticalSpacing: Theme.Space.xs) {
                    statusRow(loc.pick("Model", "Modèle"), loc.pick("On device", "Sur l’appareil"))
                    statusRow(loc.pick("Availability", "Disponibilité"), statusText)
                    statusRow(loc.pick("Answer language", "Langue des réponses"), loc.language.displayName)
                    statusRow(loc.pick("Text written by", "Texte rédigé par"),
                              text?.byModel == true ? "Apple Intelligence" : loc.pick("Fixed sentences", "Phrases fixes"))
                }
            }
            .font(Theme.Typo.callout)
            .foregroundStyle(Theme.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            SectionHeader(title: loc.pick("How it works", "Comment ça marche"))
        }
    }

    private func statusRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
            Text(value).foregroundStyle(Theme.Ink.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        switch status {
        case .ready:               loc.pick("Ready", "Prêt")
        case .needsNewerMacOS:     loc.pick("Needs macOS 26 or later", "Nécessite macOS 26 ou plus récent")
        case .deviceNotEligible:   loc.pick("This Mac isn’t eligible", "Ce Mac n’est pas compatible")
        case .turnedOff:           loc.pick("Turned off in System Settings", "Désactivée dans Réglages Système")
        case .notReady:            loc.pick("Model not ready yet (downloading)", "Modèle pas encore prêt (téléchargement)")
        case .languageUnsupported: loc.pick("Doesn’t support this language", "Ne prend pas en charge cette langue")
        }
    }

    // MARK: - Work

    private func reload() async {
        let language = loc.language
        status = InsightWriter.status(language)
        let now = Date.now
        let series = await dashboard.series(InsightRules.inputKeys,
                                            range: now.addingTimeInterval(-InsightWriter.window)...now,
                                            resolution: .fine)
        guard !Task.isCancelled else { return }
        hasHistory = (series[.cpuTotalLoad]?.count ?? 0) >= 2
        facts = InsightRules.facts(from: series)
        loadedAt = now
        cancelAnswer()   // an answer built from the previous facts must not land
        answer = nil
        // Model text in this language stays, dimmed, while the model rewrites it: one
        // swap instead of model → fixed → model. Fixed text shows first otherwise.
        let rewriting = status == .ready && !facts.isEmpty
        if !(rewriting && text?.byModel == true && shownLanguage == language) {
            show(InsightWriter.fixed(facts, language: language), in: language)
        }
        // Set on every path: a cancelled run may have left it on.
        writing = rewriting
        guard rewriting else { return }
        let written = await InsightWriter.write(facts, language: language)
        // A cancelled run was replaced by a newer one, which owns the indicator now.
        guard !Task.isCancelled else { return }
        writing = false
        show(written, in: language)
    }

    private func show(_ new: InsightText, in language: AppLanguage) {
        text = new
        shownLanguage = language
    }

    private func ask(_ q: InsightQuestion?, freeText: String = "") {
        answerTask?.cancel()
        let language = loc.language, facts = facts
        let question = q?.label(language == .fr) ?? freeText
        answering = true
        answerTask = Task {
            let a = await InsightWriter.answer(q, freeText: freeText, facts: facts, language: language)
            guard !Task.isCancelled else { return }
            answer = (question, a.text, a.byModel)
            answering = false
        }
    }

    /// The task's own reset is skipped once cancelled, so the flag is cleared here.
    private func cancelAnswer() {
        answerTask?.cancel()
        answerTask = nil
        answering = false
    }
}
