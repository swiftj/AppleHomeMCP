import XCTest
@testable import AppleHomeCore

final class RiskTierTests: XCTestCase {
    func testTiersAreOrderedFromReadToSecure() {
        XCTAssertEqual(RiskTier.allCases.sorted(), [.read, .control, .configure, .secure])
        XCTAssertLessThan(RiskTier.control, RiskTier.secure)
    }
}
