import Foundation
import SanoCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// One card of the Insights pane.
struct InsightCard: Identifiable, Equatable {
    let id: Int
    let title: String
    let body: String
}

/// What the pane shows, and who wrote it.
struct InsightText: Equatable {
    let summary: String
    let cards: [InsightCard]
    let byModel: Bool   // true = Apple Intelligence, false = fixed sentences
}

/// Suggested questions. Each is answerable from the facts alone.
enum InsightQuestion: CaseIterable, Identifiable {
    case heat, battery, together
    var id: Self { self }

    func label(_ fr: Bool) -> String {
        switch self {
        case .heat:     fr ? "Pourquoi a-t-il chauffé ?" : "Why did it get warm?"
        case .battery:  fr ? "Combien de temps tiendra la batterie ?" : "How long will the battery last?"
        case .together: fr ? "Qu’est-ce qui évolue ensemble ?" : "What moves together?"
        }
    }
}

/// Whether Apple Intelligence can write, and if not, why.
enum ModelStatus: Equatable {
    case ready, needsNewerMacOS, deviceNotEligible, turnedOff, notReady, languageUnsupported
}

/// Turns `InsightFact`s into prose. The fixed sentences are always available and are
/// the fallback for every model failure; the model only rewords them and any output
/// carrying a number the facts don't contain is thrown away.
enum InsightWriter {
    /// History window the pane reads and the sentences talk about.
    static let window: TimeInterval = 6 * 3600

    // MARK: Availability

    static func status(_ language: AppLanguage) -> ModelStatus {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                return model.supportsLocale(language.locale) ? .ready : .languageUnsupported
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return .deviceNotEligible
                case .appleIntelligenceNotEnabled: return .turnedOff
                case .modelNotReady: return .notReady
                @unknown default: return .notReady
                }
            }
        }
        #endif
        return .needsNewerMacOS
    }

    // MARK: Writing

    /// Apple Intelligence when ready, otherwise (or on any failure) the fixed sentences.
    static func write(_ facts: [InsightFact], language: AppLanguage) async -> InsightText {
        let fixed = fixed(facts, language: language)
        guard !facts.isEmpty, status(language) == .ready else { return fixed }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let fr = language == .fr
            let facts = factsBlock(fixed, language: language)
            let options = GenerationOptions(temperature: 0.2)
            do {
                // One card per request in one session: asking for all cards at once
                // made the model merge or drop some (seen in French).
                let session = LanguageModelSession(instructions: instructions(language) + "\n\n" + facts)
                var cards: [InsightCard] = []
                for card in fixed.cards {
                    try Task.checkCancellation()
                    let g = try await session.respond(
                        to: fr ? "Réécris le fait \(card.id + 1), et lui seul, sous forme de carte."
                               : "Rewrite fact \(card.id + 1), and only that fact, as a card.",
                        generating: GeneratedCard.self, options: options).content
                    cards.append(InsightCard(id: card.id, title: g.title, body: g.body))
                }
                let summary = try await session.respond(
                    to: fr ? "Écris le résumé de tous les faits en une ou deux phrases." : "Write the summary of all the facts in one or two sentences.",
                    options: options).content
                let texts = [summary] + cards.flatMap { [$0.title, $0.body] }
                guard texts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                      usesOnlyNumbers(in: sentences(fixed), texts.joined(separator: " "), language: language) else { return fixed }
                return InsightText(summary: summary, cards: cards, byModel: true)
            } catch {
                return fixed
            }
        }
        #endif
        return fixed
    }

    /// Answer a suggested question (model when ready, fixed otherwise) or free text
    /// (model only; the pane hides the field when the model is not ready).
    static func answer(_ question: InsightQuestion?, freeText: String = "",
                       facts: [InsightFact], language: AppLanguage) async -> (text: String, byModel: Bool) {
        let fr = language == .fr
        let fallback = question.map { fixedAnswer($0, facts: facts, language: language) }
            ?? (fr ? "Sano n’a pas pu répondre à partir de ce qu’il a mesuré. Essaie une des questions proposées."
                   : "Sano couldn’t answer that from what it measured. Try one of the suggested questions.")
        guard status(language) == .ready else { return (fallback, false) }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let asked = question?.label(fr) ?? freeText
            let prompt = factsBlock(fixed(facts, language: language), language: language)
                + (fr ? "\n\nQuestion : " : "\n\nQuestion: ") + asked
            do {
                let session = LanguageModelSession(instructions: instructions(language) + (fr
                    ? " Réponds à la question en deux ou trois phrases à partir des faits. Seulement si aucun fait ne s’y rapporte, dis que Sano ne l’a pas mesuré."
                    : " Answer the question in two or three sentences from the facts. Only if no fact relates to it, say Sano hasn’t measured that."))
                let text = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2)).content
                // The question itself may carry numbers the user typed; they're fair to repeat.
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      usesOnlyNumbers(in: sentences(fixed(facts, language: language)) + " " + asked, text,
                                      language: language) else { return (fallback, false) }
                return (text, true)
            } catch {
                return (fallback, false)
            }
        }
        #endif
        return (fallback, false)
    }

    private static func instructions(_ language: AppLanguage) -> String {
        language == .fr
            ? "Tu expliques au propriétaire d’un Mac ce que son Mac a fait, en phrases simples. Utilise uniquement les faits fournis. Chaque nombre que tu écris doit figurer tel quel dans les faits, avec la même unité : ne calcule, n’arrondis et n’invente aucun nombre, et n’écris pas les nombres en lettres. N’invente aucune cause absente des faits. Écris en français."
            : "You explain to a Mac’s owner what their Mac has been doing, in plain sentences. Use only the facts given. Every number you write must appear exactly as written in the facts, with the same unit: never compute, round or invent a number, and don’t spell numbers out in words. Don’t guess causes the facts don’t state. Write in English."
    }

    /// The facts as the model sees them: the fixed sentences, which already carry
    /// every number formatted for the app language.
    private static func factsBlock(_ fixed: InsightText, language: AppLanguage) -> String {
        let fr = language == .fr
        let header = fr ? "Faits mesurés par Sano sur les 6 dernières heures :" : "Facts measured by Sano over the last 6 hours:"
        return ([header] + fixed.cards.map { "\($0.id + 1). \($0.title). \($0.body)" }
                + [(fr ? "Résumé de départ : " : "Draft summary: ") + fixed.summary]).joined(separator: "\n")
    }

    /// The fixed sentences alone: what a number must come from. Not `factsBlock`,
    /// whose header and "1." "2." numbering would add numbers no fact contains.
    private static func sentences(_ fixed: InsightText) -> String {
        ([fixed.summary] + fixed.cards.flatMap { [$0.title, $0.body] }).joined(separator: " ")
    }

    private static func usesOnlyNumbers(in source: String, _ output: String, language: AppLanguage) -> Bool {
        InsightRules.numbersAreGrounded(output, in: source, frenchSeparators: language == .fr)
    }

    // MARK: Fixed sentences

    static func fixed(_ facts: [InsightFact], language: AppLanguage) -> InsightText {
        let f = Format(language)
        var cards: [(String, String)] = []
        var episode: LoadEpisode?
        var drain: BatteryDrain?
        for fact in facts {
            switch fact {
            case .loadEpisode(let e):
                episode = e
                cards.append(f.fr
                    ? ("La dernière phase lourde a commencé à \(f.time(e.start))",
                       "Elle a tenu le processeur autour de \(f.pct(e.averageLoad)) pendant \(f.dur(e.duration))"
                       + (e.peakTemperature.map { " et poussé le point chaud à \(f.temp($0))" } ?? "")
                       + (e.peakFanRPM.map { " ; les ventilateurs sont montés jusqu’à \(f.rpm($0))" } ?? "") + ".")
                    : ("The last heavy stretch started at \(f.time(e.start))",
                       "It held the CPU around \(f.pct(e.averageLoad)) for \(f.dur(e.duration))"
                       + (e.peakTemperature.map { " and pushed the hot spot to \(f.temp($0))" } ?? "")
                       + (e.peakFanRPM.map { "; the fans went up to \(f.rpm($0))" } ?? "") + "."))
            case .thermalLag(let l):
                cards.append(l.seconds == 0
                    ? (f.fr ? "La température suit la charge de près" : "Temperature tracks the load closely",
                       f.fr ? "Sur les 6 dernières heures, le point chaud et la charge du processeur ont évolué ensemble (corrélation \(f.r(l.correlation)))."
                            : "Over the last 6 hours, the hot spot and CPU load moved together (correlation \(f.r(l.correlation))).")
                    : (f.fr ? "La chaleur suit la charge avec environ \(f.dur(l.seconds)) de retard" : "Heat trails load by about \(f.dur(l.seconds))",
                       f.fr ? "Les pics plus courts réchauffent à peine le châssis. Ce sont les plus longs qui font monter la température."
                            : "Bursts shorter than that barely warm the chassis. Longer ones are what drive the temperature up."))
            case .batteryDrain(let d):
                drain = d
                cards.append(f.fr
                    ? ("Batterie : environ \(f.hours(d.hoursRemaining)) au rythme récent",
                       "Elle perd \(f.pct(d.percentPerHour)) par heure depuis \(f.time(d.since)) et en est à \(f.pct(d.percentNow)).")
                    : ("Battery: about \(f.hours(d.hoursRemaining)) left at the recent pace",
                       "It has dropped \(f.pct(d.percentPerHour)) per hour since \(f.time(d.since)) and is at \(f.pct(d.percentNow)) now."))
            case .correlation(let c):
                let a = f.metric(c.a), b = f.metric(c.b)
                cards.append(f.fr
                    ? (c.r > 0 ? "\(a.capitalizedFirst) et \(b) évoluent ensemble" : "\(a.capitalizedFirst) monte quand \(b) baisse",
                       "Leur corrélation sur les 6 dernières heures est de \(f.r(c.r)).")
                    : (c.r > 0 ? "\(a.capitalizedFirst) and \(b) move together" : "\(a.capitalizedFirst) rises when \(b) falls",
                       "Their correlation over the last 6 hours is \(f.r(c.r))."))
            }
        }

        var summary = episode.map { e in
            f.fr ? "Sur les 6 dernières heures, la dernière phase lourde a tenu le processeur près de \(f.pct(e.averageLoad)) pendant \(f.dur(e.duration))."
                 : "Over the last 6 hours, the last heavy stretch kept the CPU near \(f.pct(e.averageLoad)) for \(f.dur(e.duration))."
        } ?? (f.fr ? "Sur les 6 dernières heures, le processeur n’est jamais resté longtemps au-dessus de \(f.pct(InsightRules.highLoadPercent))."
                   : "Over the last 6 hours, the CPU never stayed above \(f.pct(InsightRules.highLoadPercent)) for long.")
        if let d = drain {
            summary += f.fr ? " Au rythme récent, la batterie tient encore environ \(f.hours(d.hoursRemaining))."
                            : " At the recent pace, the battery has about \(f.hours(d.hoursRemaining)) left."
        }
        return InsightText(summary: summary,
                           cards: cards.enumerated().map { InsightCard(id: $0, title: $1.0, body: $1.1) },
                           byModel: false)
    }

    static func fixedAnswer(_ q: InsightQuestion, facts: [InsightFact], language: AppLanguage) -> String {
        let f = Format(language)
        switch q {
        case .heat:
            guard case .loadEpisode(let e)? = facts.first(where: { if case .loadEpisode = $0 { true } else { false } }) else {
                return f.fr ? "Aucune charge lourde prolongée sur les 6 dernières heures." : "No sustained heavy load in the last 6 hours."
            }
            var s = f.fr
                ? "À partir de \(f.time(e.start)), le processeur est resté près de \(f.pct(e.averageLoad)) pendant \(f.dur(e.duration))."
                : "From \(f.time(e.start)), the CPU stayed near \(f.pct(e.averageLoad)) for \(f.dur(e.duration))."
            if let t = e.peakTemperature {
                s += f.fr ? " Le point chaud a atteint \(f.temp(t))" : " The hot spot reached \(f.temp(t))"
                s += e.peakFanRPM.map { f.fr ? ", et les ventilateurs sont montés à \(f.rpm($0))." : ", and the fans went up to \(f.rpm($0))." } ?? "."
            }
            return s
        case .battery:
            guard case .batteryDrain(let d)? = facts.first(where: { if case .batteryDrain = $0 { true } else { false } }) else {
                return f.fr ? "Sano n’a pas vu de décharge assez longue sur les 6 dernières heures pour l’estimer. Le Mac est sans doute branché."
                            : "Sano hasn’t seen a long enough discharge in the last 6 hours to estimate it. The Mac is probably plugged in."
            }
            return f.fr ? "Environ \(f.hours(d.hoursRemaining)), au rythme observé depuis \(f.time(d.since)) (\(f.pct(d.percentPerHour)) par heure)."
                        : "About \(f.hours(d.hoursRemaining)), at the pace seen since \(f.time(d.since)) (\(f.pct(d.percentPerHour)) per hour)."
        case .together:
            guard case .correlation(let c)? = facts.first(where: { if case .correlation = $0 { true } else { false } }) else {
                return f.fr ? "Aucune paire de mesures n’a évolué nettement ensemble sur les 6 dernières heures."
                            : "No two metrics moved together strongly in the last 6 hours."
            }
            return f.fr ? "\(f.metric(c.a).capitalizedFirst) et \(f.metric(c.b)), avec une corrélation de \(f.r(c.r)) sur les 6 dernières heures."
                        : "\(f.metric(c.a).capitalizedFirst) and \(f.metric(c.b)), with a correlation of \(f.r(c.r)) over the last 6 hours."
        }
    }
}

/// Number formatting in the app language.
private struct Format {
    let fr: Bool
    let locale: Locale
    init(_ language: AppLanguage) { fr = language == .fr; locale = language.locale }

    func num(_ v: Double, digits: Int = 0) -> String {
        v.formatted(.number.precision(.fractionLength(digits)).locale(locale))
    }
    func pct(_ v: Double) -> String { fr ? "\(num(v)) %" : "\(num(v))%" }
    func temp(_ v: Double) -> String { "\(num(v)) °C" }
    func rpm(_ v: Double) -> String { fr ? "\(num(v)) tr/min" : "\(num(v)) rpm" }
    func r(_ v: Double) -> String { num(v, digits: 2) }
    func time(_ d: Date) -> String { d.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)) }
    func dur(_ s: TimeInterval) -> String {
        if s < 60 { return "\(num(s)) s" }
        if s < 3600 { return "\(num(s / 60)) min" }
        return hours(s / 3600)
    }
    func hours(_ h: Double) -> String {
        let total = Int((h * 60).rounded())
        return total < 60 ? "\(total) min" : "\(total / 60) h \(String(format: "%02d", total % 60))"
    }
    func metric(_ k: MetricKey) -> String {
        switch k {
        case .cpuTotalLoad:      fr ? "la charge du processeur" : "CPU load"
        case .sensorTemperature: fr ? "le point chaud" : "the hot spot"
        case .sensorFanRPM:      fr ? "la vitesse des ventilateurs" : "fan speed"
        case .gpuUtilization:    fr ? "l’usage du GPU" : "GPU usage"
        case .memUsed:           fr ? "la mémoire utilisée" : "memory used"
        default:                 String(describing: k)
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
struct GeneratedCard {
    @Guide(description: "A short headline, under ten words")
    var title: String
    @Guide(description: "One or two plain sentences")
    var body: String
}
#endif
