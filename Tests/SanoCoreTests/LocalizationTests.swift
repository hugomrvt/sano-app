import XCTest
@testable import SanoCore

final class LocalizationTests: XCTestCase {
    func testEveryKeyHasTextInEveryLanguage() {
        for language in AppLanguage.allCases {
            for key in LocKey.allCases {
                let text = AppLanguage.table[language]?[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertFalse(text?.isEmpty ?? true, "Missing \(language.rawValue) text for \(key.rawValue)")
            }
        }
    }

    func testBatteryConditionsRespectLanguageAndHardwareReadings() {
        var raw = IOKitBatteryReader.Raw()
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: nil), "Inconnue")
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .en), "Unknown")
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .fr), "Inconnue")
        raw.batteryData["DesignCapacity"] = 100
        raw.properties["NominalChargeCapacity"] = 79
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: nil), "Vérifier la batterie")
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .en), "Check battery")
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .fr), "Vérifier la batterie")
        raw.properties["NominalChargeCapacity"] = 80
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .en), "Normal")
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .fr), "Normale")
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: nil), "Normal")
        raw.properties["BatteryHealthCondition"] = "Service Recommended"
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .fr), "Service Recommended")
    }

    func testHistoryLabelsKeepTheirOriginalIdentifiers() {
        XCTAssertEqual(ChartMetric.allCases.map(\.rawValue), ["Charge %", "Puissance W", "Courant A", "Température °C", "Tension V"])
        XCTAssertEqual(HistoryWindow.allCases.map(\.rawValue), ["1 h", "6 h", "24 h", "7 j", "Tout"])
        for metric in ChartMetric.allCases { XCTAssertEqual(ChartMetric(rawValue: metric.rawValue), metric) }
        for window in HistoryWindow.allCases { XCTAssertEqual(HistoryWindow(rawValue: window.rawValue), window) }
        XCTAssertEqual(ChartMetric.power.label(in: .en), "Power")
        XCTAssertEqual(ChartMetric.power.label(in: .fr), "Puissance")
        XCTAssertEqual(HistoryWindow.all.label(in: .en), "All")
        XCTAssertEqual(HistoryWindow.all.label(in: .fr), "Tout")
    }
}
