/// Exact SMC keys have known names. Family matches remain explicitly tentative.
public struct SMCSensorIdentity: Equatable, Sendable {
    public enum Name: Sendable {
        case air, palmRest, battery, wifi, ssd, performanceDie, efficiencyDie, cpuDie, gpu, systemPower, dcInput
    }
    public enum Confidence: Sendable { case known, likely, undocumented }

    public let name: Name?
    public let confidence: Confidence

    public init(key: String) {
        let exact: Name? = switch key {
        case "TaLP", "TaRF", "TaTP": .air
        case "Ts0P", "Ts1P": .palmRest
        case "TW0P": .wifi
        case "TH0x": .ssd
        case "PSTR": .systemPower
        case "PDTR": .dcInput
        default: nil
        }
        if let exact {
            name = exact
            confidence = .known
            return
        }
        if key.utf8.count == 4 {
            name = switch key.prefix(2) {
            case "TB" where key.hasSuffix("T"): .battery
            case "TH" where key.hasPrefix("TH0"): .ssd
            case "Tp": .performanceDie
            case "Te": .efficiencyDie
            case "TC" where key.hasSuffix("D") || key.hasSuffix("C"): .cpuDie
            case "Tg", "TG": .gpu
            default: nil
            }
        } else {
            name = nil
        }
        confidence = name == nil ? .undocumented : .likely
    }

    public var isCPUDie: Bool {
        name == .performanceDie || name == .efficiencyDie || name == .cpuDie
    }
}
