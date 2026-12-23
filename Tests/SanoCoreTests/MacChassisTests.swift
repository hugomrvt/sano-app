import XCTest
@testable import SanoCore

final class MacChassisTests: XCTestCase {
    func testKnownIdentifiersAndFallbacks() {
        let cases: [(String, MacChassis)] = [
            ("Mac14,6", .macBookPro16),
            ("MacBookPro18,3", .macBookPro14),
            ("Mac15,3", .macBookPro14Base),
            ("Mac15,12", .macBookAir),
            ("Mac16,10", .macMini),
            ("Macmini9,1", .undrawn),       // 2020 mini enclosure, not drawn
            ("iMac21,1", .iMac24),
            ("Mac13,2", .macStudio),
            ("MacPro7,1", .macPro),
            ("MacBookPro16,1", .undrawn),   // Intel: family fallback
            ("Mac99,1", .unknown),
            ("VirtualMac2,1", .unknown),
            ("", .unknown),
        ]
        for (id, expected) in cases {
            XCTAssertEqual(MacChassis.from(modelIdentifier: id), expected, id)
        }
    }
}
