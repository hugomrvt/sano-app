import XCTest
@testable import SanoCore

final class BatteryCapacityTests: XCTestCase {
    func testMaximumCapacityPercentAndRegistryFallbacks() {
        XCTAssertEqual(BatteryService.maxCapacityPercent(designMAh: 6075, fullMAh: 5238), 86)
        XCTAssertEqual(BatteryService.maxCapacityPercent(designMAh: 200, fullMAh: 159), 80)
        for invalid in [0, -1] {
            XCTAssertNil(BatteryService.maxCapacityPercent(designMAh: invalid, fullMAh: 5238))
            XCTAssertNil(BatteryService.maxCapacityPercent(designMAh: 6075, fullMAh: invalid))
        }

        var raw = IOKitBatteryReader.Raw(batteryData: [
            "DesignCapacity": 6075, "NominalChargeCapacity": 5238, "AppleRawMaxCapacity": 5088
        ])
        XCTAssertEqual(BatteryService.maxCapacityPercent(from: raw), 86)
        XCTAssertEqual(BatteryService.healthCondition(from: raw, language: .en), "Normal")
        raw.properties["NominalChargeCapacity"] = 6075
        XCTAssertEqual(BatteryService.maxCapacityPercent(from: raw), 100)
        raw.properties.removeAll()
        raw.batteryData["NominalChargeCapacity"] = nil
        XCTAssertEqual(BatteryService.maxCapacityPercent(from: raw), 84)
    }
}
