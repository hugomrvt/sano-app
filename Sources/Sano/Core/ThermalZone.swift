/// Physical sensor zones identified by their SMC keys.
public enum ThermalZone: String, CaseIterable, Sendable {
    case cpu, gpu, battery, palmRest, memory, power, airflow, other

    /// Classify an SMC key. Case-sensitive: on Apple Silicon the case of the second
    /// letter changes the family (`Tp` CPU cores vs `TP` other dies, `Ts0P` skin vs
    /// `TSVR` a regulator). Unknown keys → `.other`.
    public static func from(smcKey key: String) -> ThermalZone {
        let p = String(key.prefix(2))
        // CPU: Tp* performance / Te* efficiency cores (Apple Silicon), TC* (Intel, CPU complex).
        if p == "Tp" || p == "Te" || p == "TC" { return .cpu }
        if p == "Tg" || p == "TG" { return .gpu }
        if p == "TB" { return .battery }
        // Palm rest / skin: Ts0P, Ts1P only; the other Ts* run at die temperatures.
        if p == "Ts" && key.hasSuffix("P") { return .palmRest }
        if p == "Tm" || p == "TM" || p == "TD" { return .memory }
        if p == "TW" || p == "TN" || p == "TH" { return .power }
        // Air: TaLP / TaRF / TaTP… and TAOL. (Tf* are not sensors; the provider drops them.)
        if p == "Ta" || p == "TA" { return .airflow }
        return .other
    }
}
