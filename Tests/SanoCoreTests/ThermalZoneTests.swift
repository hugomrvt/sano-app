import XCTest
@testable import SanoCore

final class ThermalZoneTests: XCTestCase {
    func testSMCKeysAreCaseSensitive() {
        let expected: [String: ThermalZone] = [
            "Tp0A": .cpu, "Te04": .cpu, "TPD0": .other, "Tg0f": .gpu, "TB1T": .battery,
            "Ts0P": .palmRest, "Ts0C": .other, "TSVR": .other, "TaLP": .airflow, "TAOL": .airflow,
            "TH0x": .power, "TD00": .memory, "Tf06": .other,
        ]
        for (key, zone) in expected {
            XCTAssertEqual(ThermalZone.from(smcKey: key), zone, key)
        }
    }
}
